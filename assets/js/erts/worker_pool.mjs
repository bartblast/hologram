/* eslint-disable hologram/no-term-field-access -- the messages and scripts, not terms */

"use strict";

import AssetPathRegistry from "../asset_path_registry.mjs";
import Deserializer from "../deserializer.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramRuntimeError from "../errors/runtime_error.mjs";
import NodeTable from "./node_table.mjs";
import Serializer from "../serializer.mjs";
import SharedState from "./shared_state.mjs";
import Threads from "./threads.mjs";
import TrustedTypes from "../trusted_types.mjs";
import Type from "../type.mjs";
import Utils from "../utils.mjs";
import WorkerLostError from "../errors/worker_lost_error.mjs";
import WorkerRuntime from "./worker_runtime.mjs";

// For how many milliseconds a worker can take to get ready.
const START_LIMIT = 10_000;

// The page's web workers. Each one runs the page's own runtime script and loads the scripts the page
// has loaded, so it has the same functions (see WorkerRuntime, which also describes the messages).
//
// The workers have the slots from 1 to maxSize, and a slot has at most one worker in the life of the
// page. Threads.slotStates has the slots' states, and those without one are unstarted. When a slot
// starts, the page makes its channels to every other slot, also to the unstarted ones, and keeps the
// worker's ports until the worker is ready. The ports queue what is sent to the worker before that, and
// take it along when they're transferred.
//
// When a worker can't start, the page adopts its slot: it uses the ports itself, so it gets what was sent
// to the worker, and nothing is lost. A worker whose script request hangs fires no event at all, so one
// that isn't ready within START_LIMIT counts as one that can't start. It never got its ports, so nothing
// that was sent to it can run twice. A worker that can't load a script later is retired: it keeps what
// runs in it, but gets no new work.
//
// After either, no other worker is started: it would load the same scripts and fail the same way. Once a
// live reload releases one of those scripts, or a move to another build outdates it, a new worker doesn't
// need the same ones any more, so the slots that are still unstarted can start.
//
// The page keeps every function that nothing replaced when its code moves to another build, so the
// workers keep the outdated scripts too. But they go on without one they can't load, as its file can be
// gone from the server.
//
// The app goes on without a lost worker, only slower, so a warning in the console is all that tells why.
export default class WorkerPool {
  // The calls not answered yet, each as its promise's {resolve, reject} by the call's id.
  //
  // Made public to make tests easier
  static calls = new Map();

  // The failures that stop new workers, each as the digests of the scripts that the lost worker was
  // loading. One is taken off once a new worker doesn't need all of those scripts (see #isStopping()).
  // One without digests has nothing to do with the scripts, and is never taken off.
  //
  // Made public to make tests easier
  static failures = [];

  // The ports of the slots that are unstarted or starting, by the slot and then by the peer slot.
  //
  // Made public to make tests easier
  static heldPorts = new Map();

  // How many slots there are for workers. A slot has 8 bits in a process number. A worker gets the page's
  // value, since the ports go by it, and nothing promises the same hardwareConcurrency in both.
  static maxSize = Math.min(
    globalThis.navigator?.hardwareConcurrency || 1,
    255,
  );

  // The id of the next call, unique among all the workers.
  //
  // Made public to make tests easier
  static nextCallId = 0;

  // The digests of the scripts that a live reload rebuilt or deleted, see releaseScripts().
  //
  // Made public to make tests easier
  static releasedDigests = new Set();

  // What a worker runs. Here for the runtime entry file, which imports only this class.
  static runtime = WorkerRuntime;

  // The scripts the page has loaded, each as {digest, isOutdated, path}, in the order they were last
  // defined. A new worker loads them all, but goes on without an outdated one it can't load.
  //
  // Made public to make tests easier
  static scripts = [];

  // The timers that give up on the starting workers, by slot.
  //
  // Made public to make tests easier
  static startTimers = new Map();

  // The workers by slot, without the ones whose slot was adopted. Also keeps a browser from collecting a
  // worker that waits for a message.
  //
  // Made public to make tests easier
  static workers = new Map();

  // Loads the script the page has just defined, given as {digest, path}, in every worker. A script that
  // the page defined again moves to the end, as its functions replaced the ones defined since.
  //
  // isOutdated says whether the script is outdated on the page, which defines such a script when
  // something that knows no build needs it (see ScriptRegistry.defineLoaded).
  static addScript({digest, path}, isOutdated) {
    // A navigation that another one replaced can still define its script after a live reload released
    // it. The script's file can be gone by then, and a worker that can't load a script is lost.
    if ($.releasedDigests.has(digest)) {
      return;
    }

    const script = {
      digest: digest,
      isOutdated: isOutdated,
      path: path,
    };

    $.scripts = $.scripts.filter((other) => other.digest !== digest);
    $.scripts.push(script);
    Threads.postEntry({kind: "load", script: script});
  }

  // Calls the function in the worker with the given slot. The function's name is an atom, and args an
  // Erlang list. Returns a promise of the result, which rejects with what the function raised, threw or
  // exited with, or with WorkerLostError when no worker started the call.
  static call(slot, module, fun, args) {
    // What the function below throws rejects the promise, also when a term can't be serialized.
    return new Promise((resolve, reject) => {
      if (!Threads.slotStates.has(slot)) {
        throw new WorkerLostError(`worker ${slot} isn't running`);
      }

      const call = Serializer.serialize(
        Type.tuple([module, fun, args]),
        "client",
      );

      const callId = $.nextCallId++;

      // On the channel, so that the call finds the functions of the scripts added before it.
      Threads.post(slot, {type: "call", id: callId, call: call});
      $.calls.set(callId, {resolve: resolve, reject: reject});
    });
  }

  // Whether work can be given to a worker: one is live, or one can be started.
  static isAvailable() {
    return (
      [...Threads.slotStates.values()].some(
        (state) => state === "starting" || state === "ready",
      ) ||
      ($.failures.length === 0 && $.#unstartedSlot() !== null)
    );
  }

  // Takes what ScriptRegistry.outdateScripts() returned when the page's code moved to another build: the
  // digests of the scripts that became outdated, and of the ones forgotten.
  //
  // A worker started later still loads the outdated ones, since the page goes on with every function that
  // nothing replaced. It doesn't load the forgotten ones, so it can lack functions the page still has.
  static outdateScripts({forgotten, outdated}) {
    $.scripts = $.scripts
      .filter(({digest}) => !forgotten.includes(digest))
      .map((script) =>
        outdated.includes(script.digest)
          ? {...script, isOutdated: true}
          : script,
      );

    $.failures = $.failures.filter((digests) => $.#isStopping(digests));

    if (forgotten.length > 0) {
      Threads.postEntry({kind: "forget", digests: forgotten});
    }
  }

  // Takes the digests of the scripts that a live reload rebuilt or deleted. Their files are gone or
  // about to go, so a worker started later can't load them, and doesn't have to: the page they belong
  // to is loaded from the server when it's visited again, and that ends the workers.
  static releaseScripts(digests) {
    digests.forEach((digest) => $.releasedDigests.add(digest));

    $.scripts = $.scripts.filter(({digest}) => !$.releasedDigests.has(digest));

    $.failures = $.failures.filter((digests) => $.#isStopping(digests));
  }

  // Gives the rules of a sync_rules frame that the page has just applied to every worker, also to the ones
  // that start later.
  static shareRules(frame) {
    SharedState.shareRules(frame);
  }

  // Makes the page share its changes to the state from now on, and what it has collected with each worker
  // that starts.
  static shareState() {
    SharedState.install();
  }

  // Starts the slot, unless it's started already. The slot can be sent anything from then on, also when
  // its worker can't start, since the page adopts it then.
  //
  // Deps: [:erlang.time_offset/0]
  static startSlot(slot) {
    if (Threads.slotStates.has(slot)) {
      return;
    }

    $.#openChannels(slot);

    const path = globalThis.Hologram.assetManifest["hologram/runtime.js"];
    const worker = $.failures.length === 0 ? $.#createWorker(path) : null;

    if (worker === null) {
      $.#adopt(slot);
      return;
    }

    $.workers.set(slot, worker);

    worker.addEventListener("error", (event) =>
      $.#handleError(slot, path, event),
    );

    worker.addEventListener("message", (event) =>
      $.#handleMessage(slot, event.data),
    );

    // Before the snapshots, so that a worker never knows of a page without its output devices.
    ERTS.scheduler.installDevices();

    // Makes sure there is an offset to send, and that it's up to date.
    Erlang["time_offset/0"]();

    worker.postMessage({
      type: "start",
      // A live reload of the CSS replaces the asset paths only in the registry, which is empty until
      // the page is mounted.
      assetManifest:
        AssetPathRegistry.manifest ?? globalThis.Hologram.assetManifest,
      clientCreation: NodeTable.clientCreation,
      clockOrigin: $.#clockOrigin(),
      localTermHashSeed: ERTS.localTermHashSeed,
      maxSize: $.maxSize,
      scripts: $.scripts,
      sharedState: SharedState.snapshot(),
      slot: slot,
      threads: Threads.snapshot(),
      timeOffset: ERTS.keptTimeOffset,
    });

    // Right after the snapshots, so that every entry is either in it or posted to the new slot.
    $.#setSlotState(slot, "starting");

    $.#limitStart(slot);
  }

  // Returns the slot of the new worker, or null when there can't be one more. The worker can be given
  // work at once: it's queued on the ports that the page holds until the worker has loaded its scripts.
  static startWorker() {
    const slot = $.#unstartedSlot();

    if ($.failures.length > 0 || slot === null) {
      return null;
    }

    $.startSlot(slot);

    return $.workers.has(slot) ? slot : null;
  }

  // Gives the workers the asset paths that a live reload of the CSS replaced.
  static updateAssetPaths() {
    Threads.postEntry({
      kind: "assets",
      assetManifest: AssetPathRegistry.manifest,
    });
  }

  // Makes the page stand in for the slot, whose channels are made and whose worker, if there is one,
  // isn't ready. The page then handles what was sent to the slot before.
  static #adopt(slot) {
    $.#clearStartTimer(slot);

    $.workers.get(slot)?.terminate();
    $.workers.delete(slot);

    $.#setSlotState(slot, "adopted");

    $.#takeHeldPorts(slot).forEach(([peerSlot, port]) =>
      Threads.connect(slot, peerSlot, port),
    );
  }

  static #clearStartTimer(slot) {
    clearTimeout($.startTimers.get(slot));
    $.startTimers.delete(slot);
  }

  // When the page's performance.now() was 0, by the OS clock of now. Not performance.timeOrigin, see
  // WorkerRuntime.
  static #clockOrigin() {
    // Read first, so that a pause between the two clocks leaves the worker behind and not ahead. The time
    // of a worker that's ahead goes back at the connect message. That can still be by up to 1 ms, since
    // Date.now() gives whole milliseconds.
    const now = performance.now();

    return Date.now() - now;
  }

  // Returns null when the worker can't be created, for example because Trusted Types refused the URL.
  static #createWorker(path) {
    try {
      return new Worker(TrustedTypes.scriptUrl(path));
    } catch (error) {
      $.failures.push([]);

      const {name, message} = Utils.jsErrorParts(error);
      $.#warn("can't create a web worker", `${name}: ${message}`);

      return null;
    }
  }

  // An error of a starting worker means that its script couldn't be fetched, was blocked by the
  // Content Security Policy or threw. A ready worker has all its code and goes on after an error, which
  // the browser reports in the console.
  static #handleError(slot, path, event) {
    if (Threads.slotStates.get(slot) !== "starting") {
      return;
    }

    // The event has a message only when the script threw.
    const details = event.message ? `: ${event.message}` : "";

    $.#handleFailure(slot, {
      digests: [],
      reason: `${path} couldn't be fetched, was blocked by the Content Security Policy or threw an error${details}`,
    });
  }

  // Takes the digests of the scripts the worker was loading, and the reason as text. A retired worker can
  // fail again, with another script.
  static #handleFailure(slot, {digests, reason}) {
    // The page can release or outdate a script before it hears that the worker failed to load it. A new
    // worker can be started then, so there is nothing to warn about.
    if ($.#isStopping(digests)) {
      $.failures.push(digests);
      $.#warn("lost a web worker", reason);
    }

    switch (Threads.slotStates.get(slot)) {
      case "ready":
        $.#setSlotState(slot, "retired");
        break;

      case "starting":
        $.#adopt(slot);
        break;
    }
  }

  // What a worker sends before it has its ports.
  static #handleMessage(slot, message) {
    // The worker was terminated with this message on its way.
    if (Threads.slotStates.get(slot) === "adopted") {
      return;
    }

    switch (message.type) {
      case "failed":
        $.#handleFailure(slot, message);
        break;

      case "ready":
        $.#clearStartTimer(slot);
        $.#handOverPorts(slot);
        $.#setSlotState(slot, "ready");
        break;
    }
  }

  // Gives the worker its ports, along with what is queued on them.
  static #handOverPorts(slot) {
    const ports = $.#takeHeldPorts(slot);

    $.workers.get(slot).postMessage(
      {
        type: "connect",
        ports: ports,
        times: Threads.times(),
      },
      ports.map(([_peerSlot, port]) => port),
    );
  }

  static #holdPort(slot, peerSlot, port) {
    if (!$.heldPorts.has(slot)) {
      $.heldPorts.set(slot, new Map());
    }

    $.heldPorts.get(slot).set(peerSlot, port);
  }

  // Gives up on the worker of the slot when it isn't ready in time.
  static #limitStart(slot) {
    const giveUp = () =>
      $.#handleFailure(slot, {
        digests: [],
        reason: `it wasn't ready after ${START_LIMIT / 1_000} seconds`,
      });

    // When the page was frozen or busy, the worker's message can be queued behind this timer. So a second
    // one lets it be handled first.
    const checkAgain = () => $.startTimers.set(slot, setTimeout(giveUp, 0));

    $.startTimers.set(slot, setTimeout(checkAgain, START_LIMIT));
  }

  // Whether a failure to load the scripts with the given digests stops new workers: a new one has to load
  // them all too. It doesn't load a released or a forgotten one, and goes on without an outdated one.
  static #isStopping(digests) {
    return digests.every((digest) =>
      $.scripts.some(
        (script) => script.digest === digest && !script.isOutdated,
      ),
    );
  }

  // Makes the channels between the slot, which is unstarted, and every slot that has none with it yet.
  // Those are the page's own slot and the other unstarted ones, as each other slot has made its channels
  // to all of them when it was started.
  static #openChannels(slot) {
    // What the slots send to the page. An adopted slot runs no calls, only processes.
    Threads.handlers.call = ({id}) =>
      $.#settleCall(id, {
        type: "lost",
        reason: "the page stands in for it, as it couldn't start",
      });

    Threads.handlers.callAnswer = ({answer, id}) => $.#settleCall(id, answer);

    // Only a worker that was ready sends it here, see #handleMessage() for the others.
    Threads.handlers.failed = (failure, peerSlot) =>
      $.#handleFailure(peerSlot, failure);

    // The workers make only entries of the shared state, and the ones that Threads handles itself.
    Threads.handlers.entry = SharedState.applyEntry;

    Threads.handlers.start = (body) => $.startSlot(body.slot);

    for (let peerSlot = 0; peerSlot <= $.maxSize; peerSlot++) {
      if (peerSlot === slot || Threads.slotStates.has(peerSlot)) {
        continue;
      }

      const {port1, port2} = new MessageChannel();
      $.#holdPort(slot, peerSlot, port1);

      if (peerSlot === 0) {
        Threads.connect(0, slot, port2);
      } else {
        $.#holdPort(peerSlot, slot, port2);
      }
    }
  }

  // Reads a term of a worker, which tells the other threads of the term's atoms itself.
  static #read(serialized) {
    return Type.ignoringNewAtoms(() => Deserializer.deserialize(serialized));
  }

  static #setSlotState(slot, state) {
    Threads.setSlotState(slot, state);
    Threads.postEntry({kind: "slot", slot: slot, state: state});
  }

  // Settles the promise of the call with the id.
  static #settleCall(id, answer) {
    const {resolve, reject} = $.calls.get(id);
    $.calls.delete(id);

    // Reading the answer can raise too, and the call must be settled all the same.
    try {
      switch (answer.type) {
        case "errored":
          reject(new HologramRuntimeError(`${answer.name}: ${answer.message}`));
          break;

        case "lost":
          reject(new WorkerLostError(answer.reason));
          break;

        case "raised": {
          const [kind, value] = Type.tupleToArray($.#read(answer.error));

          reject(new HologramBoxedError(value, kind));
          break;
        }

        case "result":
          resolve($.#read(answer.result));
          break;
      }
    } catch (error) {
      reject(error);
    }
  }

  // Returns the slot's ports as [peerSlot, port] pairs, and holds them no more.
  static #takeHeldPorts(slot) {
    const ports = [...$.heldPorts.get(slot)];
    $.heldPorts.delete(slot);

    return ports;
  }

  // The lowest unstarted slot, or null when there is none.
  static #unstartedSlot() {
    for (let slot = 1; slot <= $.maxSize; slot++) {
      if (!Threads.slotStates.has(slot)) {
        return slot;
      }
    }

    return null;
  }

  // The text has no slot, so the console collapses the equal lines of workers that fail over the same
  // script.
  static #warn(what, reason) {
    console.warn(`Hologram: ${what}, the app goes on without it: ${reason}`);
  }
}

const $ = WorkerPool;
