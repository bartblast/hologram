"use strict";

import HologramRuntimeError from "./errors/runtime_error.mjs";

export default class BrowserLocation {
  // Made public to make tests easier
  //
  // Hands the navigation to the browser instead of doing it in the app, which is how Hologram answers
  // anything it does not mount itself: a target outside the app, or a response a page's middleware
  // or init/3 wrote itself. The browser then gets the same answer a typed-in URL would have got,
  // address bar and history included: the document is loaded afresh and a history entry is added.
  static assign(url) {
    window.location.assign(url);
  }

  // Hands a page to the browser: as a new history entry, or in place of the entry the tab is on
  // when the page was being loaded into that one.
  //
  // To a URL only a fragment apart from the address bar's, an assign or a replace would jump within
  // the document and leave this page up. So the URL goes on the entry first and the document is
  // reloaded. An entry's own URL is reloaded the same way.
  //
  // The URL can be a redirect's target that came from request params, and the browser would run a
  // javascript: one as a script in this page, so it is refused.
  static handOver(url, isInEntry) {
    if ($.#isScript(url)) {
      throw new HologramRuntimeError("can't navigate to a javascript: URL");
    }

    const isShown = $.#isShown(url);

    if (isInEntry && isShown) {
      history.replaceState(history.state, null, url);
      $.reload();
    } else if (isShown && $.#hasFragment(url)) {
      history.pushState(null, null, url);
      $.reload();
    } else if (isInEntry) {
      $.replace(url);
    } else {
      $.assign(url);
    }
  }

  // Loads the document afresh in the history entry the tab is on, whatever its URL holds. Unlike
  // replace() with the URL the address bar shows, this also loads an entry whose URL has a
  // fragment, which a replace treats as a jump within the document.
  static reload() {
    window.location.reload();
  }

  // Hands the navigation to the browser like assign() does, for a page that was being loaded into
  // the history entry the tab is on: the document is loaded afresh in that entry, and none is
  // added.
  static replace(url) {
    window.location.replace(url);
  }

  // An empty fragment counts: the browser treats a URL ending in # as a jump too.
  static #hasFragment(url) {
    return new URL(url, window.location.href).href.includes("#");
  }

  // The parsed URL decides rather than the string's prefix: the browser ignores letter case, leading
  // spaces, and tabs and newlines anywhere in the scheme.
  static #isScript(url) {
    return new URL(url, window.location.href).protocol === "javascript:";
  }

  // Whether the URL is the one the address bar shows, fragments aside.
  static #isShown(url) {
    const target = new URL(url, window.location.href);
    const shown = window.location;

    return (
      target.origin === shown.origin &&
      target.pathname === shown.pathname &&
      target.search === shown.search
    );
  }
}

const $ = BrowserLocation;
