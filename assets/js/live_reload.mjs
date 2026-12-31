"use strict";

import ERTS from "./erts.mjs";
import Interpreter from "./interpreter.mjs";
import Type from "./type.mjs";

// The half of live reload that every build reads: the digests of the page code this tab holds,
// which tell when a page's code from an earlier visit has been rebuilt since, and whether a page
// snapshot was taken with the code it would be restored into (see snapshotMatches). The half that
// acts on the server's live reload events is in dev_tools.mjs.
export default class LiveReload {
  // The digest of the bundle this tab loaded for each page, by the page module's
  // value. A bundle is named by the digest of its content, so a page the server
  // now serves under another digest has code this tab holds in an older version.
  static pageBundleDigests = new Map();

  // The digests of every bundle this tab asked for each page, by the page module's value,
  // whether or not the page then mounted: a navigation superseded after its bundle was asked
  // for may still have run it.
  static requestedPageDigests = new Map();

  // The pages whose scripts this tab let go of the waiting copies of, by the page module's
  // value (see releasePages).
  static releasedPages = new Set();

  // Whether this tab may hold the page's code in a version other than the one under the given
  // digest, the digest the server serves the page under now: it ran a script of the page under
  // another digest, or a live reload let go of the page's scripts' waiting copies. Answered only
  // where live reload runs: elsewhere a digest can change only with a deploy, which is not this
  // module's concern.
  static holdsOldPageBundle(pageModule, pageDigest) {
    if (!globalThis.Hologram.config.liveReload) {
      return false;
    }

    const pageModuleName = Type.atomToString(pageModule);

    if ($.releasedPages.has(pageModuleName)) {
      return true;
    }

    return [...$.#ranPageDigests(pageModuleName)].some(
      (digest) => digest !== pageDigest,
    );
  }

  // The digest of the bundle this tab loaded for the page, or null when it loaded none.
  static heldPageDigest(pageModule) {
    if (pageModule === null) {
      return null;
    }

    return $.pageBundleDigests.get(Type.atomToString(pageModule)) ?? null;
  }

  static recordPageBundle(pageModule, pageDigest) {
    $.pageBundleDigests.set(Type.atomToString(pageModule), pageDigest);
  }

  static recordPageBundleRequest(pageModule, pageDigest) {
    const pageModuleName = Type.atomToString(pageModule);
    const digests = $.requestedPageDigests.get(pageModuleName) ?? new Set();
    digests.add(pageDigest);
    $.requestedPageDigests.set(pageModuleName, digests);
  }

  // Lets go of the waiting copies of every script this tab ran for the given rebuilt or deleted
  // pages, which it stays off: they can be stale, and another page's plain definition may replace
  // them again (see Interpreter.releaseScriptCopies()). Such a page is loaded afresh when visited
  // again, even under a digest this tab ran, since its script may be among those let go. The pages
  // come by name, as in DevTools.handleReload(). The workers of the pool let go of the same scripts.
  static releasePages(pages) {
    for (const page of pages) {
      const digests = $.#ranPageDigests(page);

      if (digests.size > 0) {
        digests.forEach((digest) => Interpreter.releaseScriptCopies(digest));
        ERTS.workerPool?.releaseScripts(digests);
        $.releasedPages.add(page);
      }
    }
  }

  // Whether a page snapshot was taken with the code given by the page digest, the runtime digest,
  // the data model bundle digest and the chunks digest, which every build asks before it restores
  // one: the snapshot holds component state shaped by the code it was taken with, and component
  // code lives in the page bundle, in the chunks with code that pages share and, for components the
  // runtime carries, in the runtime bundle. Entity rows in that state are shaped by the data model,
  // which has a bundle of its own, and struct values by the struct code in the build's chunks. A
  // stamp the snapshot lacks reads as none, so a snapshot without stamps fits only code that has no
  // digests either.
  static snapshotMatches(
    snapshot,
    pageDigest,
    runtimeDigest,
    dataModelBundleDigest,
    chunksDigest,
  ) {
    return (
      (snapshot.pageDigest ?? null) === pageDigest &&
      (snapshot.runtimeDigest ?? null) === runtimeDigest &&
      (snapshot.dataModelBundleDigest ?? null) === dataModelBundleDigest &&
      (snapshot.chunksDigest ?? null) === chunksDigest
    );
  }

  // The digests of the page's scripts this tab may have run: the one it mounted and every one it
  // asked for.
  static #ranPageDigests(page) {
    const digests = new Set($.requestedPageDigests.get(page));
    const heldDigest = $.pageBundleDigests.get(page);

    if (heldDigest !== undefined) {
      digests.add(heldDigest);
    }

    return digests;
  }
}

const $ = LiveReload;
