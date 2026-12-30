"use strict";

import BackForward from "./back_forward.mjs";
import Bitstring from "./bitstring.mjs";
import DroppedFileRegistry from "./dropped_file_registry.mjs";
import ERTS from "./erts.mjs";
import ElementRefRegistry from "./element_ref_registry.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Inspector from "./inspector.mjs";
import Interpreter from "./interpreter.mjs";
import LiveReload from "./live_reload.mjs";
import MemoryStorage from "./memory_storage.mjs";
import MountGate from "./mount_gate.mjs";
import PageEpochs from "./page_epochs.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

// The code a page runs on besides the runtime: page bundles, chunks and the data model bundle. Where
// each is fetched from, which build it is of, and how what it announces is defined.
export default class PageCode {
  // The digests of the chunks this document was told of: the ones the document the server sent
  // carries and the ones requested since. A snapshot saves the loaded ones.
  static chunkDigests = new Set();

  // The runtime's classes every script is defined with (see @script_deps in
  // lib/hologram/compiler.ex), and the ones a single script takes: Inspector, for the regex engine's,
  // and DroppedFileRegistry, for the file system's. Read while this module loads, so none of them may
  // import this module or hologram.mjs, not even through another one.
  static #deps = {
    Bitstring: Bitstring,
    DroppedFileRegistry: DroppedFileRegistry,
    ERTS: ERTS,
    ElementRefRegistry: ElementRefRegistry,
    HologramBoxedError: HologramBoxedError,
    HologramInterpreterError: HologramInterpreterError,
    Inspector: Inspector,
    Interpreter: Interpreter,
    MemoryStorage: MemoryStorage,
    Type: Type,
    Utils: Utils,
  };

  // The modules of the pages mounted so far, whose code the tab holds.
  static #registeredPageModules = new Set();

  // Mirrors Hologram.Router.Helpers.chunk_bundle_path/1
  static chunkBundlePath(chunkDigest) {
    return `/hologram/chunk-${chunkDigest}.js`;
  }

  // The digest of the chunk files of the build the document was served from, sent in the boot data.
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
  // document has loaded never came: it could not be fetched, or the document names none. Rejected
  // then, rather than leaving the boot waiting in silence.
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
  // defineDataModel). Raises when there's none, as the bundle never ran then.
  static definePendingDataModel() {
    const define = globalThis.Hologram.pendingDataModel;

    if (define === undefined) {
      throw new HologramRuntimeError("Failed to load the data model bundle");
    }

    delete globalThis.Hologram.pendingDataModel;

    define($.#deps);
  }

  // Defines the functions of the scripts that announced themselves (see ScriptRegistry), and nothing
  // else: a worker, which has no page to mount, calls it directly.
  static definePendingScripts() {
    ScriptRegistry.defineLoaded($.#deps);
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

  // The digests of the chunks this document was told of that have loaded.
  static loadedChunkDigests() {
    return Array.from($.chunkDigests).filter((digest) =>
      ScriptRegistry.isLoaded([digest]),
    );
  }

  // Adds the given digests to the chunks this document was told of (see chunkDigests).
  static noteChunks(digests) {
    digests.forEach((digest) => $.chunkDigests.add(digest));
  }

  // Mirrors Hologram.Router.Helpers.page_bundle_path/2
  static pageBundlePath(pageModule, pageDigest) {
    return `/hologram/page-${Interpreter.moduleExName(pageModule)}-${pageDigest}.js`;
  }

  static registerPageModule(pageModule) {
    $.#registeredPageModules.add(Type.atomToString(pageModule));
  }

  // Fetches the chunks with the given digests, unless the document has them (see ScriptRegistry).
  // A chunk holds code of struct types that no bundle carries: their struct functions and their
  // protocol implementations, or the exception/1 or blame/2 of an exception type. The server names
  // the chunks a value on its way to the browser needs: those of the types whose struct or module it
  // holds, with their blame/2, and those of exception/1 only for a type whose module it holds.
  static requestChunks(digests) {
    $.noteChunks(digests);

    ScriptRegistry.request(
      digests.map((digest) => ({
        digest: digest,
        path: $.chunkBundlePath(digest),
      })),
    );
  }

  // Fetches a page's own code, which announces itself when it has run (see ScriptRegistry). A
  // bundle that cannot be fetched ends the navigation: see handleScriptFailure.
  static requestPageBundle(pageModule, pageDigest) {
    LiveReload.recordPageBundleRequest(pageModule, pageDigest);

    ScriptRegistry.request([
      {digest: pageDigest, path: $.pageBundlePath(pageModule, pageDigest)},
    ]);
  }

  // The digest of the runtime bundle this document runs, read from the path the asset manifest from
  // the boot data block holds for it.
  static runtimeDigest() {
    return $.#bundleDigest("hologram/runtime.js");
  }

  // The digest of the bundle the document's asset manifest names under the given static path, or
  // null when it names none.
  static #bundleDigest(staticPath) {
    const path = globalThis.Hologram.assetManifest?.[staticPath];

    return path?.match(/-([^-]+)\.js$/)?.[1] ?? null;
  }
}

const $ = PageCode;
