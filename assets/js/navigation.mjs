"use strict";

import ActionScheduler from "./action_scheduler.mjs";
import App from "./app.mjs";
import AwaitedReplies from "./awaited_replies.mjs";
import BackForward from "./back_forward.mjs";
import Bitstring from "./bitstring.mjs";
import BrowserLocation from "./browser_location.mjs";
import Client from "./client.mjs";
import Deserializer from "./deserializer.mjs";
import Hologram from "./hologram.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import LiveReload from "./live_reload.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageTransition from "./page_transition.mjs";
import PageUser from "./page_user.mjs";

// Gets the next page and decides whether the app or the browser shows it.
export default class Navigation {
  // How long, in milliseconds, waitToRecover waits before it checks again whether the visitor is
  // still leaving the document.
  static #LEAVING_CHECK_INTERVAL = 5_000;

  // A redirect can point at a page that redirects again, so a cycle would fetch forever without a
  // limit. Browsers stop at 20; this is lower because these hops are page renders, not lookups.
  static #MAX_REDIRECT_HOPS = 10;

  // The navigations begun so far: every click on a link, every page an action puts, every redirect
  // of a command that is followed, every page loadNewPage is asked for, and every popstate. A page
  // on its way - its fetch, a redirect's hop, the frame it is shown in - is dropped when a
  // navigation was begun after it, so that what the visitor did last is what they get.
  static count = 0;

  // Takes the next number for a navigation the visitor began (see count).
  static begin() {
    $.count += 1;

    return $.count;
  }

  // Goes where the middleware that ended a command said to go, by asking for the page there, so
  // that the page's middleware and init/3 run once.
  //
  // Given the epoch of the page the command belongs to and the count of navigations when it was
  // sent. The redirect is dropped once that page is left, and when a navigation was begun since:
  // what the visitor did last is what they get, and only the first of two redirects a double click
  // brings is followed.
  //
  // A stopped tab hands the target to the browser before anything is fetched, since loadNewPage
  // checks for the stop only after the fetch, and the target would run twice.
  static async followCommandRedirect(redirect, epoch, navigation) {
    if (PageEpochs.isLeft(epoch) || $.isTakenOver(navigation)) {
      return;
    }

    const ownNavigation = $.begin();

    if ($.isStopped()) {
      return $.loadAfresh(ownNavigation, redirect.to);
    }

    return $.#followRedirect(redirect, 0, null, ownNavigation);
  }

  static async goTo(toParam) {
    const pagePath = $.pagePath(toParam);

    // The navigation begins here rather than when the page arrives: the fetch is a round trip,
    // and going back or forward meanwhile, or asking for another page, takes over from it.
    const navigation = $.begin();
    const isTakenOver = () => $.isTakenOver(navigation);

    if ($.isStopped()) {
      return $.loadAfresh(navigation, pagePath);
    }

    return Client.fetchPage(
      (payload) =>
        isTakenOver()
          ? $.releaseClaimOf(payload)
          : $.loadNewPage(pagePath, payload),
      () => {
        if (isTakenOver()) {
          return;
        }

        $.loadAfresh(navigation, pagePath);
      },
      {isTakenOver, pagePath},
    );
  }

  // Whether a navigation loads the next page afresh: the server stopped serving this tab after a
  // deploy, or serves it across models, its next page being the new build's (see
  // DataLayer.stopped).
  static isStopped() {
    return Hologram.dataLayer?.stopped() === true;
  }

  // Whether another navigation was begun after the given one, and so takes over from it.
  static isTakenOver(navigation) {
    return $.count !== navigation;
  }

  // How the tab leaves this document for a page it can't show in-app: a response a page's
  // middleware wrote itself, a target outside the app, a page whose held code a live reload has
  // replaced, a page from a server of another build, or any page once the server stopped serving
  // this tab after a deploy or serves it across models, the next page being another build's code.
  // Only a stopped tab shows the reload notice. Nothing the person was doing is lost, once what they
  // wrote is in the store, which is waited for first, up to a deadline (see DataLayer.saved). A
  // navigation begun meanwhile takes over.
  //
  // A page meant for the history entry the browser is on goes into that entry rather than a new
  // one, so the browser lands where the server sent it rather than asking for a redirect again.
  // Given no path, the entry is reloaded as it stands.
  static async loadAfresh(navigation, pagePath, isInEntry = false) {
    await Hologram.dataLayer?.saved();

    if ($.isTakenOver(navigation)) {
      return;
    }

    $.#handOver(pagePath, isInEntry);
  }

  // Takes the page the server described, or where it says to go instead. A redirect is followed by
  // asking for the page it names, so only the page actually arrived at is mounted and only its path
  // enters history - the same trail a browser leaves, where the pages passed through on the way are
  // not places the user can go back to.
  //
  // The page goes into a new history entry, unless the id of an entry is given: that entry exists
  // already (the browser went back or forward to it) and the page is shown in its place.
  static async loadNewPage(
    pagePath,
    payload,
    hopCount = 0,
    historyEntryId = null,
  ) {
    const navigation = $.begin();

    // Asked for before the server stopped serving the tab, and answered after (see loadAfresh).
    // Ahead of the identity's check below, which waits for the server.
    if ($.isStopped()) {
      return $.loadAfresh(navigation, pagePath, historyEntryId !== null);
    }

    // The requests are awaited here so that their failures reach the catch. A redirect's hop or a
    // page asked for again loads under a navigation of its own, so when that one failed, it has
    // recovered the entry already, and this one is taken over.
    try {
      // Ahead of the redirect's check, since where a kept redirect leads was the server's answer for
      // the previous identity too.
      if (PageUser.isOfEndedIdentity(payload)) {
        return await $.#fetchForCurrentIdentity(
          payload,
          pagePath,
          hopCount,
          historyEntryId,
          navigation,
        );
      }

      if (payload.type === "redirect") {
        return await $.#followRedirect(
          payload,
          hopCount,
          historyEntryId,
          navigation,
        );
      }

      const pageModule = Deserializer.deserialize(payload.pageModule);

      // The tab holds this page's code from an earlier visit, and a live reload has rebuilt it since.
      // Running the held copy would show the page as it was before the edit, so the browser loads
      // the page afresh instead.
      if (LiveReload.holdsOldPageBundle(pageModule, payload.pageDigest)) {
        return $.loadAfresh(navigation, pagePath, historyEntryId !== null);
      }
    } catch (error) {
      $.#recoverUnlessTakenOver(navigation, pagePath, historyEntryId);

      throw error;
    }

    // A page going into an entry the browser went to saves nothing here: the page being left was
    // saved when the browser left its entry.
    let savedUrl = null;

    if (historyEntryId === null) {
      const saving = BackForward.savePageSnapshot();
      savedUrl = BackForward.pageUrl;

      await saving;
    }

    window.requestAnimationFrame(() =>
      $.#showInFrame(
        payload,
        pagePath,
        hopCount,
        historyEntryId,
        navigation,
        savedUrl,
      ),
    );
  }

  static pagePath(toParam) {
    return Bitstring.toText(
      Elixir_Hologram_Router_Helpers["page_path/1"](toParam),
    );
  }

  // Hands the history entry the browser went back or forward to over to the browser, when its page
  // can't be had. The page on screen counts as left since that Back or Forward was decided on, so
  // it runs no actions and can't stay. The browser then shows the entry's page, or its own error
  // page when there is no connection.
  //
  // Given the path of the page asked for last, that page is loaded in the entry. Given none, the
  // entry is reloaded as it stands. The caller checks first that no later navigation took over,
  // since the latest epoch is then that navigation's. Callers don't await it, so that they can
  // report their error at once.
  static async recoverEntry(navigation, pagePath = null) {
    // Nothing is going to answer for the page any more: its mount never comes, or it raised.
    PageEpochs.markDead(PageEpochs.latest());
    ActionScheduler.giveUpPendingJsInterop();

    // Not through loadAfresh, which would wait for the store again: a hung write would hold the entry
    // back twice, and a leaving that starts during the second wait would be cancelled.
    if (await $.waitToRecover(navigation)) {
      $.#handOver(pagePath, true);
    }
  }

  // A fetched page that won't be mounted lets go of the receipts its request claimed, which the
  // registry would otherwise keep updating until the next mount.
  static releaseClaimOf(payload) {
    const claim = payload?.claimedSubReceipts;

    if (claim) {
      App.subscriptionReceiptRegistry.releaseClaim(claim);
    }
  }

  // Waits until the browser can load a history entry whose page can't be had (see recoverEntry),
  // and answers whether it still should: not when a later navigation took over meanwhile.
  //
  // What the person wrote is saved first. The page can also have failed because the visitor is
  // leaving the document (see AwaitedReplies.hasRecentBeforeunload), and loading the entry would
  // then cancel that, so it waits for as long as beforeunload keeps firing. The document is usually
  // gone by then, unless the leaving was cancelled, the link was a download or the document came
  // back from the browser's back/forward cache. The save comes before that, since the visitor can
  // start to leave during it.
  static async waitToRecover(navigation) {
    await Hologram.dataLayer?.saved();

    while (
      !$.isTakenOver(navigation) &&
      AwaitedReplies.hasRecentBeforeunload()
    ) {
      await new Promise((resolve) =>
        setTimeout(resolve, $.#LEAVING_CHECK_INTERVAL),
      );
    }

    return !$.isTakenOver(navigation);
  }

  // Asks again for a page that was described for an identity that has since changed, once it's
  // known who is signed in, so that the page shown is the one the server renders for them, with
  // its middleware run for them. At the address that got the payload, so a redirect leads where it
  // leads now.
  static async #fetchForCurrentIdentity(
    payload,
    pagePath,
    hopCount,
    historyEntryId,
    navigation,
  ) {
    await Client.settleIdentity();

    if ($.isTakenOver(navigation)) {
      $.releaseClaimOf(payload);

      return null;
    }

    return $.#fetchNextPage(
      payload,
      pagePath,
      hopCount,
      historyEntryId,
      navigation,
    );
  }

  // The request goes on with the navigation of the one that brought the payload, so it takes over its
  // claim.
  static #fetchNextPage(
    payload,
    pagePath,
    hopCount,
    historyEntryId,
    navigation,
  ) {
    if (hopCount >= $.#MAX_REDIRECT_HOPS) {
      $.releaseClaimOf(payload);

      throw new HologramRuntimeError(
        `Too many redirects (over ${$.#MAX_REDIRECT_HOPS}), last one to: ${pagePath}`,
      );
    }

    const isTakenOver = () => $.isTakenOver(navigation);

    return Client.fetchPage(
      (nextPayload) =>
        isTakenOver()
          ? $.releaseClaimOf(nextPayload)
          : $.loadNewPage(pagePath, nextPayload, hopCount + 1, historyEntryId),
      () => {
        if (isTakenOver()) {
          return;
        }

        $.loadAfresh(navigation, pagePath, historyEntryId !== null);
      },
      {
        isTakenOver,
        pagePath,
        previousClaim: payload.claimedSubReceipts ?? null,
      },
    );
  }

  // Goes where a page's middleware or init/3 said to go instead, by asking for the page at the
  // address it named.
  //
  // A target outside the app carries no page module, so the browser takes it. The hop limit is
  // there because a redirect can point at a page that redirects again: a cycle would otherwise
  // fetch forever, silently.
  //
  // The hop is a round trip, and a navigation begun meanwhile takes over from it, as it would from
  // the page's frame (see loadNewPage).
  static #followRedirect(payload, hopCount, historyEntryId, navigation) {
    if (!payload.pageModule) {
      $.releaseClaimOf(payload);

      return $.loadAfresh(navigation, payload.to, historyEntryId !== null);
    }

    return $.#fetchNextPage(
      payload,
      payload.to,
      hopCount,
      historyEntryId,
      navigation,
    );
  }

  // Hands the page to the browser, or has it reload the entry it is on when given no path (see
  // loadAfresh).
  static #handOver(pagePath, isInEntry) {
    if (pagePath === null) {
      BrowserLocation.reload();
    } else {
      BrowserLocation.handOver(pagePath, isInEntry);
    }
  }

  // Puts the page just shown into a new history entry, or into the entry it was meant for.
  static #putInHistory(pagePath, historyEntryId) {
    if (historyEntryId === null) {
      history.pushState(BackForward.historyId, null, pagePath);
    } else {
      // A redirect can have led to another path than the one the entry held.
      history.replaceState(BackForward.historyId, null, pagePath);
    }

    BackForward.pagePath = window.location.pathname;
    BackForward.markPageAtLocation();
  }

  // Recovers the entry a page that can't be had was meant for (see recoverEntry). A page meant for a
  // new entry leaves the page on screen working, so there is nothing to recover then.
  static #recoverUnlessTakenOver(navigation, pagePath, historyEntryId) {
    if (historyEntryId !== null && !$.isTakenOver(navigation)) {
      $.recoverEntry(navigation, pagePath);
    }
  }

  // The part of loadNewPage that runs in the page's frame. What was checked when the page was asked
  // for can have changed since, so it's checked again.
  static #showInFrame(
    payload,
    pagePath,
    hopCount,
    historyEntryId,
    navigation,
    savedUrl,
  ) {
    // A navigation begun since takes over: another page asked for, or the browser gone back or
    // forward. Showing this page now would undo what the visitor did last, and the entry it was
    // meant for may not be the browser's any more.
    if ($.isTakenOver(navigation)) {
      $.releaseClaimOf(payload);
      return;
    }

    // The server can have stopped serving the tab while the snapshot was saved or the frame was
    // awaited, and the page then loads afresh like any other (see loadAfresh).
    if ($.isStopped()) {
      $.loadAfresh(navigation, pagePath, historyEntryId !== null);
      return;
    }

    // The identity can have changed while the snapshot was saved or the frame was awaited.
    if (PageUser.isOfEndedIdentity(payload)) {
      $.#fetchForCurrentIdentity(
        payload,
        pagePath,
        hopCount,
        historyEntryId,
        navigation,
      ).catch((error) => {
        $.#recoverUnlessTakenOver(navigation, pagePath, historyEntryId);

        throw error;
      });

      return;
    }

    // App code can have changed the left page's URL since it was saved, and Back looks for its
    // snapshot under the URL its entry has. Waiting for this save would hold the new page back. When
    // the document is left right after, the write to OPFS can be lost, and a Back to the entry from
    // another document renders its page fresh.
    if (
      historyEntryId === null &&
      BackForward.isPageAtLocation &&
      BackForward.entryUrl() !== savedUrl
    ) {
      BackForward.savePageSnapshot();
    } else if (historyEntryId === null) {
      // Its actions went on running since it was saved too. When this write is lost, a Back from
      // another document restores the earlier save, and an action that ran since runs again.
      BackForward.savePageAgainIfActionsChanged();
    }

    const previousHistoryId = BackForward.historyId;

    // The entry's id is taken in the frame that shows the page. Until then the page being left
    // is on screen, and a popstate meanwhile saves it under its own entry's id, or takes an
    // entry the browser makes for a jump to a #fragment for it (see
    // BackForward.handlePopstateEvent).
    BackForward.historyId = historyEntryId ?? BackForward.newHistoryId();

    // Before the destination appears, so that the focus its appearance settles leaves the
    // focused element scrolled into view, as on a document load, rather than being scrolled
    // back off screen.
    window.scrollTo(0, 0);

    const previousEpoch = PageEpochs.domEpoch;

    try {
      PageTransition.show(payload);
    } catch (error) {
      $.releaseClaimOf(payload);

      if (PageEpochs.domEpoch === previousEpoch) {
        // The page on screen is still the one that was to be left, and stays under its own entry,
        // unless the browser has left it already, for the entry the new page was meant for.
        BackForward.historyId = previousHistoryId;
        $.#recoverUnlessTakenOver(navigation, pagePath, historyEntryId);
      } else {
        // The page left is given up, so the new one stands under its own URL, where a reload gets it.
        PageTransition.fail();
        $.#putInHistory(pagePath, historyEntryId);
      }

      throw error;
    }

    $.#putInHistory(pagePath, historyEntryId);
  }
}

const $ = Navigation;
