/* eslint-disable hologram/no-term-field-access -- the messages and scripts, not terms */

"use strict";

import AssetPathRegistry from "../asset_path_registry.mjs";
import Deserializer from "../deserializer.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramRuntimeError from "../errors/runtime_error.mjs";
import NodeTable from "./node_table.mjs";
import Serializer from "../serializer.mjs";
import TrustedTypes from "../trusted_types.mjs";
import Type from "../type.mjs";
import Utils from "../utils.mjs";
import WorkerLostError from "../errors/worker_lost_error.mjs";
import WorkerRuntime from "./worker_runtime.mjs";

// The page's web workers. Each one runs the page's own runtime script and loads the scripts the page
// has loaded, so it has the same functions (see WorkerRuntime, which also describes the messages).
//
// A worker that couldn't load a script is lost, and no other is started after that: it would load the
// same scripts and fail the same way. Once a live reload releases one of those scripts, a new worker
// doesn't load the same ones any more, so workers are started again. The workers that run already have
// their scripts, so they stay.
//
// The app goes on without a lost worker, only slower, so a warning in the console is all that tells why.
export default class WorkerPool {
  // The failures that stop new workers, each as the digests of the scripts that the lost worker was
  // loading. One without digests has nothing to do with the scripts, and is never taken off.
  //
  // Made public to make tests easier
  static failures = [];

  // How many workers can live at the same time.
  static maxSize = globalThis.navigator?.hardwareConcurrency || 1;

  // The id of the next call, unique among all the workers.
  //
  // Made public to make tests easier
  static nextCallId = 0;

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

  // The live workers by id, each as {worker, state, calls}. The state is "starting" until the worker
  // has loaded the scripts it was started with, and "ready" from then on. The calls are the ones not
  // answered yet, each as its promise's {resolve, reject} by the call's id.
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

  // Calls the function in the worker with the given id. The function's name is an atom, and args an
  // Erlang list. Returns a promise of the result, which rejects with what the function raised, threw or
  // exited with, or with WorkerLostError when the worker was lost before it started the call.
  static call(id, module, fun, args) {
    // What the function below throws rejects the promise, also when a term can't be serialized.
    return new Promise((resolve, reject) => {
      const entry = $.workers.get(id);

      if (entry === undefined) {
        throw new WorkerLostError(`worker ${id} isn't running`);
      }

      const call = Serializer.serialize(
        Type.tuple([module, fun, args]),
        "client",
      );

      const callId = $.nextCallId++;
      entry.calls.set(callId, {resolve: resolve, reject: reject});

      entry.worker.postMessage({type: "call", id: callId, call: call});
    });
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

    const path = globalThis.Hologram.assetManifest["hologram/runtime.js"];
    let worker;

    try {
      worker = new Worker(TrustedTypes.scriptUrl(path));
    } catch (error) {
      // For example, Trusted Types refused the URL.
      $.failures.push([]);

      const {name, message} = Utils.jsErrorParts(error);
      $.#warn("can't create a web worker", `${name}: ${message}`);

      return null;
    }

    const id = $.nextId++;
    const entry = {worker: worker, state: "starting", calls: new Map()};
    $.workers.set(id, entry);

    worker.addEventListener("error", (event) =>
      $.#handleError(id, path, event),
    );

    worker.addEventListener("message", (event) =>
      $.#handleMessage(id, entry, event.data),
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
      // Not performance.timeOrigin, see WorkerRuntime.
      clockOrigin: Date.now() - performance.now(),
      localTermHashSeed: ERTS.localTermHashSeed,
      scripts: $.scripts,
      timeOffset: ERTS.keptTimeOffset,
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
  //
  // Browsers deliver a worker's errors and messages in the order they came up, though no spec says so.
  // So a worker that is starting here hasn't said it's ready before the error, and has started no call.
  static #handleError(id, path, event) {
    if ($.workers.get(id)?.state !== "starting") {
      return;
    }

    // The event has a message only when the script threw.
    const details = event.message ? `: ${event.message}` : "";

    $.#loseWorker(id, {
      digests: [],
      reason: `${path} couldn't be fetched, was blocked by the Content Security Policy or threw an error${details}`,
      startedCalls: [],
    });
  }

  // Takes the worker's entry as well, since a lost worker still answers the calls it has started.
  static #handleMessage(id, entry, message) {
    switch (message.type) {
      case "errored":
      case "raised":
      case "result":
        $.#settleCall(entry, message);

        if (!$.workers.has(id)) {
          $.#terminateIfDone(entry);
        }

        break;

      case "failed":
        // The worker can be lost already, with this message on its way.
        if ($.workers.has(id)) {
          $.#loseWorker(id, message);
        }

        break;

      case "ready":
        entry.state = "ready";
        break;
    }
  }

  static #hasReleased(digests) {
    return digests.some((digest) => $.releasedDigests.has(digest));
  }

  // Takes the digests of the scripts the worker was loading, the reason as text and the ids of the
  // calls that the worker had started. Those have all their code and can have had effects already, so
  // they finish. The other ones never run.
  static #loseWorker(id, {digests, reason, startedCalls}) {
    const entry = $.workers.get(id);
    $.workers.delete(id);

    for (const [callId, {reject}] of entry.calls) {
      if (!startedCalls.includes(callId)) {
        entry.calls.delete(callId);
        reject(new WorkerLostError(reason));
      }
    }

    $.#terminateIfDone(entry);

    // The worker can fail to load a script before or after the page hears that it was released. When
    // it's released already, a new worker can be started, so there is nothing to warn about.
    if (!$.#hasReleased(digests)) {
      $.failures.push(digests);
      $.#warn("lost a web worker", reason);
    }
  }

  static #postToAll(message) {
    $.workers.forEach(({worker}) => worker.postMessage(message));
  }

  // Settles the promise of the call that the message answers.
  static #settleCall({calls}, message) {
    const call = calls.get(message.id);

    // Only a guard: a call is answered once, and one rejected with its worker never ran, as the runtime
    // script has nothing left to throw once it listens for messages.
    if (call === undefined) {
      return;
    }

    const {resolve, reject} = call;
    calls.delete(message.id);

    // Reading the answer can raise too, and the call must be settled all the same.
    try {
      switch (message.type) {
        case "errored":
          reject(
            new HologramRuntimeError(`${message.name}: ${message.message}`),
          );
          break;

        case "raised": {
          const [kind, value] = Type.tupleToArray(
            Deserializer.deserialize(message.error),
          );

          reject(new HologramBoxedError(value, kind));
          break;
        }

        case "result":
          resolve(Deserializer.deserialize(message.result));
          break;
      }
    } catch (error) {
      reject(error);
    }
  }

  // Ends a lost worker once it has answered the calls it had started.
  static #terminateIfDone({calls, worker}) {
    if (calls.size === 0) {
      worker.terminate();
    }
  }

  // The text has no worker id, so the console collapses the equal lines of workers that fail over the
  // same script.
  static #warn(what, reason) {
    console.warn(`Hologram: ${what}, the app goes on without it: ${reason}`);
  }
}

const $ = WorkerPool;
