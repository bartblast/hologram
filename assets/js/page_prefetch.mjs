"use strict";

import App from "./app.mjs";
import Client from "./client.mjs";
import Config from "./config.mjs";
import Navigation from "./navigation.mjs";
import PageEpochs from "./page_epochs.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

// Events
import ClickEvent from "./events/click_event.mjs";

// The pages fetched ahead of a click, and the click that goes to one.
export default class PagePrefetch {
  // Made public to make tests easier
  static pages = new Map();

  // Whether a press can become a click that navigates: one of the main button or the first finger,
  // judged by the same modifier rule as the click itself. A touch that turns into a scroll or a long
  // press passes too, since it looks the same as a tap when it starts, and the head start on taps is
  // worth more than the requests those waste.
  static canPressNavigate(event) {
    return (
      event.isPrimary && event.button === 0 && !ClickEvent.isEventIgnored(event)
    );
  }

  static clear() {
    $.pages.clear();
  }

  // Made public to make tests easier
  //
  // What a prefetch found instead of a page: a denial that has no error page, or a response the
  // page's middleware or init/3 wrote itself. The entry is kept rather than dropped, so that a click
  // hands the target straight to the browser instead of fetching it again.
  static handleNotPage(mapKey) {
    const mapValue = $.pages.get(mapKey);

    if (typeof mapValue === "undefined") {
      return;
    }

    // A navigation begun after the click takes over (see load).
    if (mapValue.isNavigateConfirmed) {
      $.pages.delete(mapKey);

      if (Navigation.isTakenOver(mapValue.navigation)) {
        return;
      }

      Navigation.loadAfresh(mapValue.navigation, mapValue.pagePath);
    } else {
      mapValue.isPage = false;
    }
  }

  // Made public to make tests easier
  static handleSuccess(mapKey, payload) {
    const mapValue = $.pages.get(mapKey);

    if (typeof mapValue === "undefined") {
      return;
    }

    // A prefetch made before the last mount, answering into an entry the same link made since: the
    // receipts its request claimed went with that mount, and the page mounted from them would lose
    // the ones the tab holds now. The entry's own fetch answers it.
    if (
      payload.claimedSubReceipts &&
      !App.subscriptionReceiptRegistry.claims.has(payload.claimedSubReceipts)
    ) {
      return;
    }

    $.#releaseClaim(mapValue);

    // A navigation begun after the click takes over (see load).
    if (mapValue.isNavigateConfirmed) {
      $.pages.delete(mapKey);

      if (!Navigation.isTakenOver(mapValue.navigation)) {
        // As for a prefetched page (see load).
        if (mapValue.isBoundByMount) {
          payload.isPrefetched = true;
        }

        Navigation.loadNewPage(mapValue.pagePath, payload);
      } else {
        // Dropped for the later navigation, so no mount will take its claim.
        Navigation.releaseClaimOf(payload);
      }
    } else {
      mapValue.payload = payload;
    }
  }

  static load(action, node) {
    const toParam = $.#getToParam(action);
    const pagePath = Navigation.pagePath(toParam);

    if ($.#isLoadedAfresh()) {
      Navigation.loadAfresh(Navigation.begin(), pagePath);
      return;
    }

    // A click that no pointer press came before - Enter on a focused link, a screen reader,
    // element.click() - finds nothing prefetched, and one whose press came long ago finds a stale
    // page, so the click fetches the page itself then. Its fetch is still on its way below, so the
    // click confirms the navigation and the fetch finishes it. Being a navigation's, the fetch
    // binds the page's subscriptions with its request, unless another navigation came between two
    // clicks that share it (see below).
    $.prefetch(action, node, false);

    const mapKey = $.#mapKey(node, pagePath);
    const mapValue = $.pages.get(mapKey);

    if (mapValue.isPage === false) {
      // Handed to the browser, which takes over from any page still on its way.
      const navigation = Navigation.begin();

      $.pages.delete(mapKey);
      Navigation.loadAfresh(navigation, pagePath);
    } else if (mapValue.payload === null) {
      // The navigation begins at the click, while the page is still being fetched, so that going
      // back or forward meanwhile, or another click, takes over from it.
      //
      // A click that comes back to the page after another navigation took over sends no request, so
      // the page's switch of the subscriptions still has the number of the first click. The
      // navigation in between can have switched them with a higher one, and the connection refuses
      // the page's then, so its mount has to bind them.
      if (
        mapValue.isNavigateConfirmed &&
        Navigation.isTakenOver(mapValue.navigation)
      ) {
        mapValue.isBoundByMount = true;
      }

      mapValue.isNavigateConfirmed = true;
      mapValue.navigation = Navigation.begin();
    } else {
      $.pages.delete(mapKey);
      Navigation.loadNewPage(pagePath, mapValue.payload);
    }
  }

  // With isPrefetch false the fetch is the one of a click that found nothing prefetched (see load).
  static prefetch(action, node, isPrefetch = true) {
    // The page will be loaded afresh rather than from what a prefetch would bring.
    if ($.#isLoadedAfresh()) {
      return;
    }

    $.#ensureDomNodeHasHologramId(node);

    const toParam = $.#getToParam(action);
    const pagePath = Navigation.pagePath(toParam);

    const mapKey = $.#mapKey(node, pagePath);

    if (!$.pages.has(mapKey) || $.#isTimedOut(mapKey)) {
      // The page it replaces is never mounted, and its claim would otherwise be kept up to date
      // until the next mount.
      $.#releaseClaim($.pages.get(mapKey));

      const mapValue = {
        isNavigateConfirmed: false,
        isPage: true,
        pagePath: pagePath,
        payload: null,
        timestamp: Date.now(),
      };

      $.pages.set(mapKey, mapValue);

      // The click sets its navigation after the fetch starts, so it is read when asked for.
      const fetchOpts = isPrefetch
        ? {isPrefetch: true, pagePath}
        : {
            isTakenOver: () => Navigation.isTakenOver(mapValue.navigation),
            pagePath,
          };

      // A prefetch keeps whatever the server described, a page or a redirect, and acts on it only
      // once the user commits to going there - following a redirect on hover would fetch pages
      // nobody asked for.
      Client.fetchPage(
        (payload) => {
          // The entry can have timed out and been replaced by one of the same link, which this
          // answer then fills. The replaced fetch's switch of the subscriptions can be refused, as
          // for a click that comes back to the page (see load), and the newer fetch can be a
          // prefetch, which switches nothing. So the mount has to bind them.
          if ($.pages.get(mapKey) !== mapValue) {
            payload.isPrefetched = true;
          }

          $.handleSuccess(mapKey, payload);
        },
        () => {
          // The entry can have timed out and been replaced by one of the same link, which is
          // answered by a fetch of its own.
          if ($.pages.get(mapKey) === mapValue) {
            $.handleNotPage(mapKey);
          }
        },
        fetchOpts,
      );
    }
  }

  static #ensureDomNodeHasHologramId(node) {
    if (typeof node.__hologramId__ === "undefined") {
      node.__hologramId__ = Utils.uuidv7();
    }
  }

  // Deps: [:maps.get/2]
  static #getToParam(dispatch) {
    return Erlang_Maps["get/2"](
      Type.atom("to"),
      Erlang_Maps["get/2"](Type.atom("params"), dispatch),
    );
  }

  // Whether the browser loads a link's page rather than the app. It does in a tab the server
  // stopped serving, and when the page on screen runs no actions any more: a Back or Forward has
  // left it, or its epoch is dead (see PageEpochs.deadEpochs). The click takes over from
  // whatever was to replace that page, like the Back or Forward, or the reload that waits after a
  // restored page's first render raised (see Navigation.recoverEntry). So if the link's own request
  // failed too, the page would stay. One that has just arrived and waits for its mount isn't such a
  // page.
  static #isLoadedAfresh() {
    return Navigation.isStopped() || PageEpochs.isLeft(PageEpochs.domEpoch);
  }

  static #isTimedOut(mapKey) {
    return (
      Date.now() - $.pages.get(mapKey).timestamp > Config.fetchPageTimeoutMs
    );
  }

  static #mapKey(node, pagePath) {
    return `${node.__hologramId__}:${pagePath}`;
  }

  static #releaseClaim(mapValue) {
    Navigation.releaseClaimOf(mapValue?.payload);
  }
}

const $ = PagePrefetch;
