/* eslint-disable hologram/no-term-field-access -- the messages and scripts, not terms */

"use strict";

import AssetPathRegistry from "../asset_path_registry.mjs";
import ERTS from "../erts.mjs";
import HologramRuntimeError from "../errors/runtime_error.mjs";
import Interpreter from "../interpreter.mjs";
import NodeTable from "./node_table.mjs";
import PageCode from "../page_code.mjs";
import PortedFunctions from "../ported_functions.mjs";
import TrustedTypes from "../trusted_types.mjs";

// Runs the runtime in a web worker, which has no document and mounts no page. The page tells it what
// to do with messages, plain objects with a type:
//
//   * start - the page's values, and the scripts it has loaded so far. Always the first message
//   * load - a script the page has loaded since
//   * release - the digests of scripts that a live reload rebuilt
//   * assets - the asset manifest, after a live reload of the CSS
//
// The worker answers start with ready, and an error in start or load with failed.
//
// Messages are handled in the order they were posted, and importing a script is synchronous, so what
// the page posts after a script finds the script's functions defined.
export default class WorkerRuntime {
  // The data layer's class (see data_layer.mjs), or null for an app without a data model. The runtime
  // entry file passes it to run().
  //
  // Made public to make tests easier
  static dataLayer = null;

  // Whether a script failed to load. The worker's code is incomplete then, so it handles no message
  // from there on.
  //
  // Made public to make tests easier
  static hasFailed = false;

  // Made public to make tests easier
  static handleMessage(event) {
    if ($.hasFailed) {
      return;
    }

    const message = event.data;

    switch (message.type) {
      case "assets":
        AssetPathRegistry.populate(message.assetManifest);
        break;

      case "load":
        $.#failOnError(() => $.#loadScripts([message.script]));
        break;

      case "release":
        message.digests.forEach((digest) =>
          Interpreter.releaseScriptCopies(digest),
        );
        break;

      case "start":
        $.#failOnError(() => $.#start(message));
        break;
    }
  }

  static run(dataLayer) {
    $.dataLayer = dataLayer;

    globalThis.addEventListener("message", $.handleMessage);
  }

  // Calls the function, and when it raises, tells the page that the worker failed.
  static #failOnError(fun) {
    try {
      fun();
    } catch (error) {
      $.hasFailed = true;

      globalThis.postMessage({
        type: "failed",
        reason: String(error),
        startedCalls: [],
      });
    }
  }

  static #importScripts(paths) {
    globalThis.importScripts(
      ...paths.map((path) => TrustedTypes.scriptUrl(path)),
    );
  }

  // Imports the scripts, each given as {digest, path}, and defines their functions. A script can't tell
  // its digest without a document, so what the scripts left behind is matched with them by order.
  static #loadScripts(scripts) {
    if (scripts.length === 0) {
      return;
    }

    $.#importScripts(scripts.map(({path}) => path));

    const pendingScripts = globalThis.Hologram.pendingScripts ?? [];

    if (pendingScripts.length !== scripts.length) {
      const paths = scripts.map(({path}) => path).join(", ");

      throw new HologramRuntimeError(
        `Failed to run script: ${pendingScripts.length} of ${scripts.length} announced themselves: ${paths}`,
      );
    }

    pendingScripts.forEach((pendingScript, index) => {
      pendingScript.digest = scripts[index].digest;
    });

    PageCode.definePendingScripts();
  }

  static #start({
    assetManifest,
    clientCreation,
    localTermHashSeed,
    scripts,
    timeOffset,
    timeOrigin,
  }) {
    // First, since the functions defined below can make identifiers and read the clock.
    NodeTable.clientCreation = clientCreation;
    ERTS.localTermHashSeed = localTermHashSeed;
    ERTS.keptTimeOffset = timeOffset;
    ERTS.clockOffset = performance.timeOrigin - timeOrigin;
    globalThis.Hologram.assetManifest = assetManifest;

    // Before the data layer's functions, which include the struct functions of the model's entity types.
    // The runtime of a build without a data layer sets the constants to null itself.
    if (globalThis.Hologram.sync === undefined) {
      $.#importScripts([assetManifest["hologram/data-model.js"]]);
      PageCode.definePendingDataModel();
    }

    // Before the scripts, so that a script's own functions replace them, as on the page.
    PortedFunctions.define();
    $.dataLayer?.defineManuallyPortedFunctions();

    AssetPathRegistry.populate(assetManifest);

    $.#loadScripts(scripts);

    globalThis.postMessage({type: "ready"});
  }
}

const $ = WorkerRuntime;
