"use strict";

import BootData from "./boot_data.mjs";
import Deserializer from "./deserializer.mjs";
import LiveReload from "./live_reload.mjs";
import PageCode from "./page_code.mjs";
import ScriptRegistry from "./script_registry.mjs";

// The scripts the document came with: its page bundle and the chunks its page needs, which its
// mount waits for, and the scripts that loaded the runtime itself.
export default class InitialScripts {
  // The digests of the scripts the document the server sent carries script elements for, besides
  // the runtime: its page bundle and the chunks its page needs. A document that names none (a test
  // one) has none.
  static digests() {
    const pageDigest = globalThis.Hologram.initialPageDigest;
    const chunkDigests = globalThis.Hologram.initialChunkDigests ?? [];

    return pageDigest === undefined
      ? chunkDigests
      : [pageDigest, ...chunkDigests];
  }

  // The scripts that digests() names, each as {digest, path}, the path built the way a navigation
  // builds the one it requests.
  static list() {
    const pageDigest = globalThis.Hologram.initialPageDigest;

    const chunkScripts = (globalThis.Hologram.initialChunkDigests ?? []).map(
      (digest) => ({digest: digest, path: PageCode.chunkBundlePath(digest)}),
    );

    if (pageDigest === undefined) {
      return chunkScripts;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const pageModule = Deserializer.deserialize(BootData.data.pageModule);

    return [
      {
        digest: pageDigest,
        path: PageCode.pageBundlePath(pageModule, pageDigest),
      },
      ...chunkScripts,
    ];
  }

  // Takes out of the page the scripts Hologram.UI.Runtime renders for the first load only, which
  // the client render leaves out: the ones that loaded the runtime bundle, the data model bundle,
  // the document's chunks and its page bundle. Its inline script has removed itself already, and its
  // boot data block is taken out by BootData.removeBlock. The page bundle is found by the digest,
  // not the page module, since a snapshot restore mounts the snapshot's page.
  //
  // A script still loading keeps loading when its element is removed. The scripts the runtime
  // requested since the document loaded are not taken out, as the element of a loaded script holds
  // nothing the page needs.
  static remove() {
    const paths = new Set(
      (globalThis.Hologram.initialChunkDigests ?? []).map((digest) =>
        PageCode.chunkBundlePath(digest),
      ),
    );

    ["hologram/data-model.js", "hologram/runtime.js"].forEach((staticPath) => {
      const path = globalThis.Hologram.assetManifest?.[staticPath];

      if (path) {
        paths.add(path);
      }
    });

    const pageDigest = globalThis.Hologram.initialPageDigest;
    const pageBundleSuffix = pageDigest ? `-${pageDigest}.js` : null;

    document.querySelectorAll("script[src]").forEach((script) => {
      // The attribute, as the property holds the absolute URL.
      const src = script.getAttribute("src");

      const isPageBundle =
        pageBundleSuffix !== null &&
        src.startsWith("/hologram/page-") &&
        src.endsWith(pageBundleSuffix);

      if (paths.has(src) || isPageBundle) {
        script.remove();
      }
    });
  }

  // Marks failed the document's own scripts (see digests) that fail: the ones that can't be
  // fetched, and the ones that ran without announcing themselves, as a script with a syntax error
  // does (see ScriptRegistry.markFailedUnlessAnnounced). The ones that failed before
  // this point are read from what the shell recorded (see Hologram.UI.Runtime), the rest as they
  // fail. A script's error and load events don't bubble, so they are caught in the capture phase,
  // and a load event never reaches the window. A script is told by its path, which the URL's path
  // ends with, so that a script of another tool whose file name ends with the same digest isn't
  // taken for it. By its end, since the app can be served under a path of its own. The server
  // writes a src with no query string or fragment, so a script whose src has one, like a copy
  // another tool loads with a version of its own, is another request, whose failure says nothing
  // about the document's own, even while that one still loads. A script of another tool can have a
  // src that isn't a URL, which the src property then gives as written, and which is none of the
  // document's own.
  static track() {
    $.#recordPageBundle();

    const initialScripts = $.list();

    const withInitialDigest = (src, callback) => {
      let url;

      // URL.canParse would read better, but Safari has it only from version 17.
      try {
        url = new URL(src, document.baseURI);
      } catch {
        return;
      }

      // By the serialized URL, since a bare ? or # leaves search and hash empty.
      if (url.href.includes("?") || url.href.includes("#")) {
        return;
      }

      const script = initialScripts.find(({path}) =>
        url.pathname.endsWith(path),
      );

      if (script !== undefined) {
        callback(script.digest);
      }
    };

    // A script with the address of one that has its functions defined or kept, like one another tool
    // adds with a query string of its own, says nothing about the code Hologram has. Marked failed, its
    // file would be fetched again on the next need, and left out of a copy of the page saved
    // meanwhile.
    const markFailed = (src) =>
      withInitialDigest(
        src,
        (digest) =>
          !ScriptRegistry.isLoaded([digest]) &&
          !ScriptRegistry.isKept(digest) &&
          ScriptRegistry.markFailed(digest),
      );

    const markFailedUnlessAnnounced = (src) =>
      withInitialDigest(src, (digest) =>
        ScriptRegistry.markFailedUnlessAnnounced(digest),
      );

    // Told by name and namespace rather than with instanceof, which an element of another realm
    // fails. An SVG script has no src, and the document's own scripts are HTML ones. An error a
    // script raises targets the window, which has no name.
    const isScript = (event) =>
      event.target.localName === "script" &&
      event.target.namespaceURI === "http://www.w3.org/1999/xhtml";

    window.addEventListener(
      "error",
      (event) => isScript(event) && markFailed(event.target.src),
      true,
    );

    document.addEventListener(
      "load",
      (event) => isScript(event) && markFailedUnlessAnnounced(event.target.src),
      true,
    );

    // The shell's listeners give way to these, which see every event from here on, and what they
    // recorded is replayed once. Nothing is recorded twice or kept after.
    window.removeEventListener(
      "error",
      globalThis.Hologram._recordFailedScript,
      true,
    );

    document.removeEventListener(
      "load",
      globalThis.Hologram._recordLoadedScript,
      true,
    );

    (globalThis.Hologram._failedScripts ?? []).forEach(markFailed);
    (globalThis.Hologram._loadedScripts ?? []).forEach(
      markFailedUnlessAnnounced,
    );

    delete globalThis.Hologram._failedScripts;
    delete globalThis.Hologram._loadedScripts;
    delete globalThis.Hologram._recordFailedScript;
    delete globalThis.Hologram._recordLoadedScript;
  }

  // The document's own page bundle runs whether or not its first mount does, so a live reload must
  // know of it before then (see DevTools.handleReload()).
  static #recordPageBundle() {
    const pageDigest = globalThis.Hologram.initialPageDigest;

    if (pageDigest !== undefined) {
      LiveReload.recordPageBundleRequest(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Deserializer.deserialize(BootData.data.pageModule),
        pageDigest,
      );
    }
  }
}

const $ = InitialScripts;
