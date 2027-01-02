"use strict";

import BackForward from "./back_forward.mjs";
import ERTS from "./erts.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Interpreter from "./interpreter.mjs";
import LiveReload from "./live_reload.mjs";
import MountGate from "./mount_gate.mjs";
import PageEpochs from "./page_epochs.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Type from "./type.mjs";
import scriptDeps from "./script_deps.mjs";

// The code a page runs on besides the runtime: page bundles, chunks and the data model bundle. Where
// each is fetched from, which build it is of, and how what it announces is defined.
export default class PageCode {
  // The digests of the chunks this document was told of: the ones the document the server sent
  // carries and the ones requested since. A snapshot saves the loaded ones, but for the code of
  // other pages (see snapshotChunkDigests).
  static chunkDigests = new Set();

  // Made public to make tests easier
  // For each page mounted so far, by its module's name, the digests of the chunks it was mounted
  // with, over all its mounts: a page whose code the tab holds keeps that code when it is mounted
  // again.
  static mountedChunkDigests = new Map();

  // Made public to make tests easier
  // The build of the last page the server described to the tab with a navigation's payload, as
  // {buildDigest, chunksDigest}, each null when the payload names none, which a server of an earlier
  // release sends. Null until a navigation: the build is the document's then.
  //
  // It is one value for the whole tab, since the tab holds each function once. A page whose code the
  // tab holds keeps that code when it is mounted again, so its own code can be of an earlier build.
  // A restore from a snapshot brings no payload and leaves the build as it is.
  static pageBuild = null;

  // The modules of the pages mounted so far, whose code the tab holds.
  static #registeredPageModules = new Set();

  // The digest of all the bundles of the build that the last page the server described is of (see
  // pageBuild), or null when the server named none.
  static buildDigest() {
    return $.pageBuild === null
      ? (globalThis.Hologram.buildDigest ?? null)
      : $.pageBuild.buildDigest;
  }

  // Mirrors Hologram.Router.Helpers.chunk_bundle_path/1
  static chunkBundlePath(chunkDigest) {
    return `/hologram/chunk-${chunkDigest}.js`;
  }

  // The digest of the chunk files of the build the document was served from, sent in the boot data.
  // Navigations don't move it, unlike pageChunksDigest: page snapshots are stamped with it and
  // compared with it, so if it moved, Back and Forward would refuse the snapshots taken before a
  // navigation to a page of another build.
  static chunksDigest() {
    return globalThis.Hologram.chunksDigest ?? null;
  }

  static dataModelBundleDigest() {
    return $.#bundleDigest("hologram/data-model.js");
  }

  // Sets globalThis.Hologram.sync from the data model bundle, which a build with a data layer loads
  // next to the runtime (see Hologram.Compiler.build_data_model_js/1). The bundle cannot set it when
  // it runs: its terms are built with the runtime's classes, and it can run before the runtime does.
  // So it leaves a function behind and dispatches hologram:dataModelLoaded, and this calls the
  // function with the deps, whichever of the two scripts ran first. Resolves at once when the
  // runtime set the constants itself, which a build without a data layer does, to null.
  //
  // The document's async scripts hold back its load event, so a bundle that is not in when the
  // document has loaded never came: the browser could not load it, it loaded without leaving its
  // function, or the document names none. Rejected then with which of these it was, as far as the
  // document tells (see #dataModelFailure), rather than leaving the boot waiting in silence.
  static defineDataModel() {
    if (globalThis.Hologram.sync !== undefined) {
      return Promise.resolve();
    }

    return new Promise((resolve, reject) => {
      const settle = () => {
        document.removeEventListener("hologram:dataModelLoaded", settle);
        window.removeEventListener("load", settle);

        try {
          $.definePendingDataModel();
          resolve();
        } catch (error) {
          reject(error);
        }
      };

      if (
        globalThis.Hologram.pendingDataModel !== undefined ||
        document.readyState === "complete"
      ) {
        settle();
      } else {
        document.addEventListener("hologram:dataModelLoaded", settle);
        window.addEventListener("load", settle);
      }
    });
  }

  // Defines the functions of the scripts that announced themselves (see ScriptRegistry), and lets
  // the waiting mount through when they were the last ones it waited for.
  static defineLoadedScripts() {
    let defineError = null;

    try {
      $.definePendingScripts();
    } catch (error) {
      defineError = error;
    }

    if (defineError === null) {
      MountGate.settle();
      return;
    }

    // The scripts defined besides one whose definitions raised still let the mount through. The
    // definition's error is raised first, and one the mount raises after it, in a task of its own,
    // so that neither hides the other.
    try {
      MountGate.settle();
    } catch (settleError) {
      setTimeout(() => {
        throw settleError;
      });
    }

    throw defineError;
  }

  // Sets globalThis.Hologram.sync by calling the function the data model bundle left behind (see
  // defineDataModel). Raises when there's none, with the reason where the document tells it.
  static definePendingDataModel() {
    const define = globalThis.Hologram.pendingDataModel;

    if (define === undefined) {
      const reason = $.#dataModelFailure();

      throw new HologramRuntimeError(
        `Failed to load the data model bundle${reason === null ? "" : `: ${reason}`}`,
      );
    }

    delete globalThis.Hologram.pendingDataModel;

    Type.ignoringNewAtoms(() => define(scriptDeps()));
  }

  // Defines the functions of the scripts that announced themselves (see ScriptRegistry), and nothing
  // else: a worker, which has no page to mount, calls it directly.
  static definePendingScripts() {
    Type.ignoringNewAtoms(() => ScriptRegistry.defineLoaded(scriptDeps()));
  }

  // A page bundle or a chunk failed, one the document carried from the start or one requested
  // since (see ScriptRegistry.failureHandler). When the mount waits for it, the mount is never
  // going to run, so the epoch is recorded dead: what belongs to it is dropped rather than held
  // (see ActionRunner.run). A script no longer required belongs to a navigation a later one
  // superseded, and its failure says nothing about the one now in flight.
  //
  // Answers whether the failure is one the tab is prepared for, which is what keeps it from being
  // raised: a chunk that only a snapshot restore waits for, which goes on without the snapshot when
  // it cannot have it.
  static handleScriptFailure(digest) {
    if (MountGate.requires(digest)) {
      MountGate.cancel();
      PageEpochs.markDead(PageEpochs.latest());

      return false;
    }

    return BackForward.isRestoreWaitingFor(digest);
  }

  static isPageModuleRegistered(pageModule) {
    return $.#registeredPageModules.has(Type.atomToString(pageModule));
  }

  // Adds the given digests to the chunks this document was told of (see chunkDigests).
  static noteChunks(digests) {
    digests.forEach((digest) => $.chunkDigests.add(digest));
  }

  // Adds the given digests to the chunks the given page was mounted with (see mountedChunkDigests).
  static noteMountedChunks(pageModule, digests) {
    const pageName = Type.atomToString(pageModule);
    const mountedDigests = $.mountedChunkDigests.get(pageName) ?? new Set();

    digests.forEach((digest) => mountedDigests.add(digest));
    $.mountedChunkDigests.set(pageName, mountedDigests);
  }

  // Marks every script the tab knows outdated, as its page code moves to another build (see
  // ScriptRegistry.outdateScripts). The web workers do the same (see WorkerPool.outdateScripts).
  //
  // For a tab whose first page has mounted. Called before the scripts of the new build's page are
  // required (see MountGate.require) and requested, since they'd be outdated as well otherwise.
  static outdateScripts() {
    const {forgotten, outdated} = ScriptRegistry.outdateScripts();

    ERTS.workerPool?.outdateScripts({forgotten: forgotten, outdated: outdated});
  }

  // Mirrors Hologram.Router.Helpers.page_bundle_path/2
  static pageBundlePath(pageModule, pageDigest) {
    return `/hologram/page-${Interpreter.moduleExName(pageModule)}-${pageDigest}.js`;
  }

  // The digest of the chunk files of the build that the last page the server described is of (see
  // pageBuild), or null when the server named none.
  static pageChunksDigest() {
    return $.pageBuild === null ? $.chunksDigest() : $.pageBuild.chunksDigest;
  }

  static registerPageModule(pageModule) {
    $.#registeredPageModules.add(Type.atomToString(pageModule));
  }

  // Fetches the chunks with the given digests, unless the document has them (see ScriptRegistry).
  // A chunk holds code that pages share, or code of struct types that no bundle carries: their struct
  // functions and their protocol implementations, or the exception/1 or blame/2 of an exception type.
  // The server names the chunks with shared code that a page uses, and the chunks a value on its way
  // to the browser needs: those of the types whose struct or module it holds, with their blame/2, and
  // those of exception/1 only for a type whose module it holds.
  //
  // For what knows no build: a pushed action, a command's reply and a restore from a snapshot. An
  // outdated chunk whose functions the tab has isn't defined again for them, and one that was set
  // aside when it arrived is defined before this returns (see ScriptRegistry.request). The chunks a
  // navigation's payload names go through requestPageChunks.
  static requestChunks(digests) {
    $.noteChunks(digests);

    if (ScriptRegistry.request($.#chunkScripts(digests))) {
      $.#defineScriptsAgain();
    }
  }

  // Fetches a page's own code, which announces itself when it has run (see ScriptRegistry), or
  // defines it again when the tab has it from another build (see #requestPageScripts). A bundle that
  // cannot be fetched ends the navigation: see handleScriptFailure.
  static requestPageBundle(pageModule, pageDigest) {
    LiveReload.recordPageBundleRequest(pageModule, pageDigest);

    $.#requestPageScripts([
      {digest: pageDigest, path: $.pageBundlePath(pageModule, pageDigest)},
    ]);
  }

  // Fetches the chunks a navigation's payload names, as requestChunks does, or defines again the ones
  // the tab has from another build (see #requestPageScripts).
  static requestPageChunks(digests) {
    $.noteChunks(digests);
    $.#requestPageScripts($.#chunkScripts(digests));
  }

  // The digest of the runtime bundle this document runs, read from the path the asset manifest from
  // the boot data block holds for it.
  static runtimeDigest() {
    return $.#bundleDigest("hologram/runtime.js");
  }

  // The digests of the chunks a snapshot of the given page saves: the loaded chunks this document
  // was told of, without the code that only other pages share (see ScriptRegistry.isSharedPageCode).
  // Which of the struct types' chunks the page's state needs is not known here, so they are all in,
  // and a chunk too many costs a restore one cached fetch. The code a page shares with others is
  // known, though: it is among the chunks the page was mounted with. The rest would have a restore
  // fetch and wait for the code of every page visited in the tab.
  static snapshotChunkDigests(pageModule) {
    const mountedDigests = $.mountedChunkDigests.get(
      Type.atomToString(pageModule),
    );

    return Array.from($.chunkDigests).filter(
      (digest) =>
        ScriptRegistry.isLoaded([digest]) &&
        (!ScriptRegistry.isSharedPageCode(digest) ||
          mountedDigests?.has(digest) === true),
    );
  }

  // Takes the build of the page the given navigation payload describes (see pageBuild). The digests
  // have no order, so a payload of an older build moves the tab back to it.
  static takePageBuild(payload) {
    $.pageBuild = {
      buildDigest: payload.buildDigest ?? null,
      chunksDigest: payload.chunksDigest ?? null,
    };
  }

  // The digest of the bundle the document's asset manifest names under the given static path, or
  // null when it names none.
  static #bundleDigest(staticPath) {
    const path = globalThis.Hologram.assetManifest?.[staticPath];

    return path?.match(/-([^-]+)\.js$/)?.[1] ?? null;
  }

  // The chunks with the given digests, as the scripts ScriptRegistry takes.
  static #chunkScripts(digests) {
    return digests.map((digest) => ({
      digest: digest,
      path: $.chunkBundlePath(digest),
    }));
  }

  // Why the data model bundle left no function behind, or null when nothing tells. A worker has no
  // document to tell it.
  //
  // It is read from what the shell recorded (see Hologram.UI.Runtime), which is only read here, as
  // InitialScripts.track() replays it later. A script also fails when the browser fetched it but
  // refused it, like one with a wrong MIME type, and one with a syntax error loads but never runs.
  static #dataModelFailure() {
    if (globalThis.document === undefined) {
      return null;
    }

    const {_failedScripts: failedScripts, _loadedScripts: loadedScripts} =
      globalThis.Hologram;

    const failedUrl = failedScripts?.find($.#isDataModelBundleUrl);

    if (failedUrl !== undefined) {
      return `the browser couldn't load ${failedUrl}`;
    }

    const loadedUrl = loadedScripts?.find($.#isDataModelBundleUrl);

    if (loadedUrl !== undefined) {
      return `${loadedUrl} loaded but didn't define the data model`;
    }

    const hasScript = Array.from(document.querySelectorAll("script[src]")).some(
      (script) => $.#isDataModelBundleUrl(script.src),
    );

    return hasScript ? null : "the page has no script tag for it";
  }

  // Defines the functions of the scripts ScriptRegistry put back to be defined. An error a definition
  // raises is raised outside the current call, so that it doesn't cut short the navigation, the
  // restore or the pushed action that needs the scripts. The script is failed by then.
  //
  // It leaves the waiting mount alone, unlike defineLoadedScripts: while a navigation asks for its
  // scripts, the mount can still be the one of the navigation it replaces, and its own mount checks
  // the scripts by itself (see MountGate.mountWhenReady).
  static #defineScriptsAgain() {
    try {
      $.definePendingScripts();
    } catch (error) {
      queueMicrotask(() => {
        throw error;
      });
    }
  }

  // Whether the script with the given src is the data model bundle. Told by the name the compiler
  // gives the bundle (see Hologram.Compiler.data_model_bundle/3), since the asset manifest comes with
  // the boot data, which is read only once the data model is defined. By the end of the URL's path,
  // since the app can be served under a path of its own. A script of another tool can have a src that
  // isn't a URL.
  static #isDataModelBundleUrl(src) {
    let url;

    // URL.canParse would read better, but Safari has it only from version 17.
    try {
      url = new URL(src, document.baseURI);
    } catch {
      return false;
    }

    return /\/hologram\/data-model-[^/-]+\.js$/.test(url.pathname);
  }

  // Gets the given scripts, each given as {digest, path} and named by the server for the current
  // build, and makes the outdated ones current again (see ScriptRegistry.renew). The ones whose code
  // the tab has are defined again before this returns, over what other builds' scripts defined since,
  // and the rest are fetched.
  static #requestPageScripts(scripts) {
    const renewedDigests = ScriptRegistry.renew(scripts);

    if (renewedDigests.length > 0) {
      $.#defineScriptsAgain();
    }

    // One that was defined again just now and raised is failed, and isn't to be fetched by the same
    // call.
    ScriptRegistry.request(
      scripts.filter(({digest}) => !renewedDigests.includes(digest)),
    );
  }
}

const $ = PageCode;
