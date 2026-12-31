"use strict";

import AssetPathRegistry from "./asset_path_registry.mjs";
import Client from "./client.mjs";
import DatabaseNotice from "./database_notice.mjs";
import ERTS from "./erts.mjs";
import ErrorOverlay from "./error_overlay.mjs";
import LiveReload from "./live_reload.mjs";
import MountedPage from "./mounted_page.mjs";
import PageTransition from "./page_transition.mjs";
import ServerErrorOverlay from "./server_error_overlay.mjs";
import Type from "./type.mjs";
import UncaughtErrorOverlay from "./uncaught_error_overlay.mjs";

const OVERLAY_ID = "hologram-live-reload-error-overlay";

// The query param a swapped stylesheet's URL carries, so that the browser fetches it afresh.
const SWAP_PARAM = "_hologram_css";

// The client half of the dev tools behind one class: the runtime reaches the error overlays, the dev
// database notice and what live reload does on the server's events only from here. The half of live
// reload that every build reads, the digests of the page code this tab holds, is in
// live_reload.mjs.
export default class DevTools {
  // The copies a swap adds while it runs, which are not swapped themselves.
  static #swapCopies = new WeakSet();

  // The stylesheet links being swapped, each with whether another swap was asked
  // for meanwhile.
  static #swaps = new WeakMap();

  // Counts the swaps, so that two swaps in the same millisecond get different URLs.
  static #swapCount = 0;

  // The pages arrive as the server names them ("Elixir.MyApp.HomePage"), which is the
  // text of the page module atom. The tab reloads when its own page is among them,
  // or the page an error page was rendered in place of, or the page a navigation in flight is
  // loading, which would otherwise mount code the rebuild let go of, or when every tab must: the
  // runtime, data model or chunk scripts changed, or an asset of the app other than CSS did.
  // The scripts of the rebuilt or deleted pages it stays off are let go (see
  // LiveReload.releasePages()).
  static handleReload(
    pages,
    currentPageModule,
    requestedPageModule = null,
    loadingPageModule = null,
  ) {
    if (
      pages === "all" ||
      pages.includes(Type.atomToString(currentPageModule)) ||
      (requestedPageModule &&
        pages.includes(Type.atomToString(requestedPageModule))) ||
      (loadingPageModule &&
        pages.includes(Type.atomToString(loadingPageModule)))
    ) {
      $.reload();
      return;
    }

    LiveReload.releasePages(pages);
  }

  // Taken down once a live reload compiled, whether or not it rebuilt the page this
  // tab shows: a rebuilt page reloads the tab, which takes the overlay down with the
  // document, and a live reload that left the page as it was still compiled the code
  // the error was in.
  static hideErrorOverlay() {
    ErrorOverlay.hide(OVERLAY_ID);
  }

  static hideServerError() {
    ServerErrorOverlay.hide();
  }

  // Registers the listeners of the server's live reload events on the event stream. The events carry
  // plain JSON, when they carry anything, rather than serialized terms: the server builds them
  // outside any page, from a compile error and a list of page names.
  static listenToStream(eventSource) {
    eventSource.addEventListener("compilation_error", (event) => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      $.showErrorOverlay(JSON.parse(event.data));
    });

    eventSource.addEventListener("compiled", () => {
      $.hideErrorOverlay();
    });

    // The code compiled, but the dev database isn't in step with it: the page is paused behind the
    // dev database notice, which the page's own runtime doesn't run. It comes in place of a
    // compiled event, so the compilation error overlay goes too.
    eventSource.addEventListener("database_mismatch", () => {
      $.hideErrorOverlay();
      DatabaseNotice.mount(document, {
        csrfToken: () => globalThis.Hologram.csrfToken,
        userSeal: () => globalThis.Hologram.pageUserSeal,
        takeRefusal: (response, sentToken, mayRecover, sentSeal) =>
          Client.takeRefusal(response, sentToken, mayRecover, sentSeal),
      });
    });

    eventSource.addEventListener("css_changed", (event) => {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      $.swapStylesheets(JSON.parse(event.data));
    });

    eventSource.addEventListener("reload", (event) => {
      $.handleReload(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        JSON.parse(event.data),
        MountedPage.module(),
        MountedPage.requestedPageModule(),
        PageTransition.loadingPageModule,
      );
    });
  }

  static reload() {
    document.location.reload();
  }

  // Phoenix's live reload runs in an iframe its plug adds to every page, and reloads the tab on
  // any change to a file its patterns match, Hologram's own bundles among them. Where Hologram's
  // live reload runs, it does that job for the page, so the iframe goes before the page renders.
  // Where it does not, Phoenix's is the only one, so the iframe stays. The iframe is told by its
  // path, which an endpoint path prefix or the :suffix option only add to.
  static removePhoenixReloader() {
    if (!globalThis.Hologram.config.liveReload) {
      return;
    }

    document
      .querySelectorAll('iframe[src*="/phoenix/live_reload/frame"]')
      .forEach((iframe) => iframe.remove());
  }

  // The diagnostic arrives already read into lines of toned segments. The
  // server has the compiler's output in hand, so it works out how the lines
  // read and nothing here has to make sense of them.
  //
  // Not dismissable: a compilation error leaves the page meaningless, and the
  // overlay goes away once a live reload compiles.
  static showErrorOverlay(lines) {
    ErrorOverlay.show({
      content: lines,
      heading: "Compilation Error",
      id: OVERLAY_ID,
    });
  }

  // The lines arrive read the way showErrorOverlay() takes them.
  static showServerError(lines) {
    ServerErrorOverlay.show(lines);
  }

  static showUncaughtError(error) {
    UncaughtErrorOverlay.show(error);
  }

  // Loads the app's CSS afresh, without reloading the page. The stylesheets come from the
  // app's own static files, so a stylesheet from another origin is left alone, and so is
  // one marked data-no-reload, the attribute Phoenix's live reload skips too.
  //
  // The app's asset paths come with a CSS change, by static path, as the server has them
  // then, and the asset path registry takes them, so that a later render links them, and so do
  // the workers of the pool. A stylesheet whose asset the registry now names by another path,
  // such as the plain file once a digested copy no longer holds its content, is swapped to that
  // path.
  static swapStylesheets(appAssetManifest = null) {
    if (appAssetManifest !== null) {
      $.#takeAppAssetPaths(appAssetManifest);
    }

    const pageOrigin = document.location.origin;

    document.querySelectorAll('link[rel="stylesheet"]').forEach((link) => {
      if (
        !$.#swapCopies.has(link) &&
        !link.hasAttribute("data-no-reload") &&
        new URL(link.href).origin === pageOrigin
      ) {
        $.#swapStylesheet(link);
      }
    });
  }

  static #freshStylesheetUrl(link) {
    const url = new URL(link.href);
    const newestPath = $.#newestAssetPath(url.pathname);

    if (newestPath !== null) {
      url.pathname = newestPath;
    }

    url.searchParams.set(SWAP_PARAM, `${Date.now()}-${++$.#swapCount}`);

    return url.toString();
  }

  // The path the asset path registry names the asset linked by the given URL path by, when it is
  // another one, else null. The asset is told by its static path, the URL path with the leading
  // slash and the digest `mix phx.digest` names a copy with taken off, read the way the server
  // reads it, so that a stylesheet linked by any copy of the asset, or by a path the registry no
  // longer holds, finds the asset's path. A URL path that can't be decoded, or an asset the
  // registry doesn't know, is left as it is.
  static #newestAssetPath(urlPath) {
    if (AssetPathRegistry.manifest === null) {
      return null;
    }

    let path;

    try {
      path = decodeURIComponent(urlPath);
    } catch {
      return null;
    }

    const relativePath = path.replace(/^\//, "");
    const digestMatch = relativePath.match(/^(.+)-([0-9a-f]{32})(.*)$/);
    const staticPath = digestMatch
      ? digestMatch[1] + digestMatch[3]
      : relativePath;
    const assetPath = AssetPathRegistry.manifest[staticPath];

    return assetPath !== undefined && assetPath !== path ? assetPath : null;
  }

  // The link element stays: the virtual DOM holds it, so it is given the fresh URL rather than
  // replaced. A copy loads the fresh stylesheet first and keeps the page styled while the
  // link loads it again, from the cache, which leaves no moment without the styles. A copy
  // that fails to load leaves the link as it is: a link whose new URL fails loses its styles.
  //
  // The virtual DOM keeps the old URL in its vnode, but it patches attributes from vnode to
  // vnode, so a later render with the same URL leaves the fresh one in place. A render that
  // removes the link, or recreates it, which it does when the URL in the template changes,
  // ends the swap: the browser fires no event for a link that left the document.
  static #swapStylesheet(link) {
    const runningSwap = $.#swaps.get(link);

    if (runningSwap) {
      runningSwap.isAskedAgain = true;
      return;
    }

    // A disabled stylesheet applies to nothing, so it takes the fresh URL right away, with no
    // copy. One disabled by its attribute is not loaded at all, and neither it nor a copy would
    // fire an event; it loads the fresh URL once enabled. One disabled through its style sheet
    // object gets a new, enabled one with the URL, which is disabled again once it loads.
    const isSheetDisabled = link.sheet?.disabled === true;

    if (link.hasAttribute("disabled") || isSheetDisabled) {
      if (isSheetDisabled) {
        link.addEventListener(
          "load",
          () => {
            if (link.sheet) link.sheet.disabled = true;
          },
          {once: true},
        );
      }

      link.href = $.#freshStylesheetUrl(link);
      return;
    }

    const freshUrl = $.#freshStylesheetUrl(link);
    const swap = {isAskedAgain: false};

    // Every listener is removed once the swap ends: one left on the link would answer a later
    // swap's event.
    const listenerRemovals = [];

    const listen = (element, type, listener) => {
      element.addEventListener(type, listener);

      listenerRemovals.push(() => element.removeEventListener(type, listener));
    };

    $.#swaps.set(link, swap);

    const copy = link.cloneNode();
    $.#swapCopies.add(copy);
    // The browser hides a nonce attribute once the element is in the document, so it is read
    // from the property, which keeps it.
    copy.nonce = link.nonce || link.getAttribute("nonce") || "";
    copy.href = freshUrl;

    const observer = new MutationObserver(() => {
      if (!link.isConnected) {
        finish();
      }
    });

    const finish = () => {
      listenerRemovals.forEach((removeListener) => removeListener());
      observer.disconnect();
      copy.remove();
      $.#swaps.delete(link);

      if (swap.isAskedAgain) {
        // A link a render recreated meanwhile is another element, found anew.
        if (link.isConnected) {
          $.#swapStylesheet(link);
        } else {
          $.swapStylesheets();
        }
      }
    };

    const onCopyLoaded = () => {
      listen(link, "load", finish);
      listen(link, "error", finish);
      link.href = freshUrl;
    };

    listen(copy, "load", onCopyLoaded);
    listen(copy, "error", finish);

    observer.observe(link.parentNode, {childList: true});
    link.after(copy);
  }

  static #takeAppAssetPaths(appAssetManifest) {
    if (AssetPathRegistry.entries === null) {
      AssetPathRegistry.populate(globalThis.Hologram.assetManifest);
    }

    AssetPathRegistry.replaceAppEntries(appAssetManifest);
    ERTS.workerPool?.updateAssetPaths();
  }
}

const $ = DevTools;
