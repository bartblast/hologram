/* eslint-disable hologram/no-term-field-access -- the messages and scripts, not terms */

"use strict";

import AssetPathRegistry from "../asset_path_registry.mjs";
import ERTS from "../erts.mjs";
import NodeTable from "./node_table.mjs";
import TrustedTypes from "../trusted_types.mjs";
import WorkerRuntime from "./worker_runtime.mjs";

// The page's web workers. Each one runs the page's own runtime script and loads the scripts the page
// has loaded, so it has the same functions (see WorkerRuntime, which also describes the messages).
//
// A worker that couldn't load a script is lost, and no other is started after that: it would load the
// same scripts and fail the same way. Once a live reload releases one of those scripts, a new worker
// doesn't load the same ones any more, so workers are started again. The workers that run already have
// their scripts, so they stay.
export default class WorkerPool {
  // The failures that stop new workers, each as the digests of the scripts that the lost worker was
  // loading. One without digests has nothing to do with the scripts, and is never taken off.
  //
  // Made public to make tests easier
  static failures = [];

  // How many workers can live at the same time.
  static maxSize = globalThis.navigator?.hardwareConcurrency || 1;

  // The id of the next worker. An id isn't used again after its worker is lost.
  //
  // Made public to make tests easier
  static nextId = 0;

  // The digests of the scripts that a live reload rebuilt, see releaseScripts().
  //
  // Made public to make tests easier
  static releasedDigests = new Set();

  // What a worker runs. Here for the runtime entry file, which imports only this class.
  static runtime = WorkerRuntime;

  // The scripts the page has loaded, each as {digest, path}, in the order they were defined. A new
  // worker loads them all.
  //
  // Made public to make tests easier
  static scripts = [];

  // The live workers by id, each as {worker, state}. The state is "starting" until the worker has
  // loaded the scripts it was started with, and "ready" from then on.
  //
  // Made public to make tests easier
  static workers = new Map();

  // Loads the script the page has just defined, given as {digest, path}, in every worker.
  static addScript(script) {
    // A navigation that another one replaced can still define its script after a live reload released
    // it. The script's file can be gone by then, and a worker that can't load a script is lost.
    if ($.releasedDigests.has(script.digest)) {
      return;
    }

    $.scripts.push(script);
    $.#postToAll({type: "load", script: script});
  }

  // Whether work can be given to a worker: one is live, or one can be started.
  static isAvailable() {
    return $.workers.size > 0 || $.failures.length === 0;
  }

  // Takes the digests of the scripts that a live reload rebuilt. Their files are deleted, so a worker
  // started later can't load them, and doesn't have to: the page they belong to is loaded from the
  // server when it's visited again, and that ends the workers.
  //
  // The scripts of deleted pages aren't released yet, because live reload names only the pages it built.
  static releaseScripts(digests) {
    const released = [...digests];

    released.forEach((digest) => $.releasedDigests.add(digest));

    $.scripts = $.scripts.filter(({digest}) => !$.releasedDigests.has(digest));

    $.failures = $.failures.filter((failure) => !$.#hasReleased(failure));

    $.#postToAll({type: "release", digests: released});
  }

  // Returns the id of the new worker, or null when there can't be one more. The worker can be given
  // work at once: it handles its messages in order, so the work waits for the scripts.
  //
  // Deps: [:erlang.time_offset/0]
  static startWorker() {
    if ($.failures.length > 0 || $.workers.size >= $.maxSize) {
      return null;
    }

    let worker;

    try {
      worker = new Worker(
        TrustedTypes.scriptUrl(
          globalThis.Hologram.assetManifest["hologram/runtime.js"],
        ),
      );
    } catch {
      // For example, Trusted Types refused the URL.
      $.failures.push([]);
      return null;
    }

    const id = $.nextId++;
    $.workers.set(id, {worker: worker, state: "starting"});

    worker.addEventListener("error", () => $.#handleError(id));

    worker.addEventListener("message", (event) =>
      $.#handleMessage(id, event.data),
    );

    // Makes sure there is an offset to send, and that it's up to date.
    Erlang["time_offset/0"]();

    worker.postMessage({
      type: "start",
      // A live reload of the CSS replaces the asset paths only in the registry, which is empty until
      // the page is mounted.
      assetManifest:
        AssetPathRegistry.manifest ?? globalThis.Hologram.assetManifest,
      clientCreation: NodeTable.clientCreation,
      localTermHashSeed: ERTS.localTermHashSeed,
      scripts: $.scripts,
      timeOffset: ERTS.keptTimeOffset,
      timeOrigin: performance.timeOrigin,
    });

    return id;
  }

  // Gives the workers the asset paths that a live reload of the CSS replaced.
  static updateAssetPaths() {
    $.#postToAll({type: "assets", assetManifest: AssetPathRegistry.manifest});
  }

  // An error of a starting worker means that its script couldn't be fetched, was blocked by the
  // Content Security Policy or threw. A ready worker has all its code and goes on after an error, which
  // the browser reports in the console.
  static #handleError(id) {
    if ($.workers.get(id)?.state === "starting") {
      $.#loseWorker(id, []);
    }
  }

  static #handleMessage(id, message) {
    // A message can already be on its way when its worker is lost.
    if (!$.workers.has(id)) {
      return;
    }

    switch (message.type) {
      case "failed":
        $.#loseWorker(id, message.digests);
        break;

      case "ready":
        $.workers.get(id).state = "ready";
        break;
    }
  }

  static #hasReleased(digests) {
    return digests.some((digest) => $.releasedDigests.has(digest));
  }

  // Takes the digests of the scripts the worker was loading.
  static #loseWorker(id, digests) {
    const {worker} = $.workers.get(id);

    // The worker can fail to load a script before or after the page hears that it was released.
    if (!$.#hasReleased(digests)) {
      $.failures.push(digests);
    }

    $.workers.delete(id);
    worker.terminate();
  }

  static #postToAll(message) {
    $.workers.forEach(({worker}) => worker.postMessage(message));
  }
}

const $ = WorkerPool;
