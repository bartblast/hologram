/* eslint-disable hologram/no-term-field-access -- the messages and scripts, not terms */

"use strict";

import AssetPathRegistry from "../asset_path_registry.mjs";
import Deserializer from "../deserializer.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramRuntimeError from "../errors/runtime_error.mjs";
import Interpreter from "../interpreter.mjs";
import NodeTable from "./node_table.mjs";
import PageCode from "../page_code.mjs";
import PortedFunctions from "../ported_functions.mjs";
import ScriptRegistry from "../script_registry.mjs";
import Serializer from "../serializer.mjs";
import SharedState from "./shared_state.mjs";
import Threads from "./threads.mjs";
import TrustedTypes from "../trusted_types.mjs";
import Type from "../type.mjs";
import Utils from "../utils.mjs";

// Runs the runtime in a web worker, which has no document and mounts no page. The page posts two
// messages to it, plain objects with a type:
//
//   * start - the worker's slot, the page's values, and the scripts it has loaded so far, each as
//     {digest, isOutdated, path} (see WorkerPool.scripts)
//   * connect - the worker's ports, each with its peer slot, and the page's times (see Threads.times()),
//     once the worker is ready
//
// Everything else comes over the channels (see Threads), in envelopes with these bodies:
//
//   * call - a function to run, as the serialized tuple {module, function, args}, and the call's id
//   * entry - a change to what the threads share, with one of these kinds:
//       * assets - the asset manifest, after a live reload of the CSS
//       * forget - the digests of scripts that the page has to fetch to define them again, so the worker
//         needn't keep the functions that define them either
//       * load - a script whose functions the page has defined since the start, for the first time or
//         again, given as in start
//       * slot - the new state of a slot
//       * status - the processes that started and ended, see ProcessStatus. Threads handles these itself
//       * rules - the rules a server enforces in place of the bundle's
//       * atoms, env, appEnv, persistentTerm and workingDirectory - see SharedState
//   * spawn - a process to start, and the other bodies of RemoteProcesses
//
// The worker answers start with ready, and an error in start or load with failed, which has the reason
// as text and the digests of the scripts it was loading, none when the error came before them. A failed
// start is told in a plain message, as ready is, since the worker has no ports yet. A failed load is told
// over the channel to the page, so it gets there before the lost answers that it leads to. The worker goes
// on without an outdated script it can't load, with no answer.
//
// It answers a call over the channel, in a callAnswer body with the call's id. So the page first gets all
// that the call's process has sent and what the worker knows of the PIDs in the answer (see ProcessStatus).
// The answer is a plain object with one of these types:
//
//   * result - what the function returned, serialized
//   * raised - what it raised, threw or exited with, as the serialized tuple {kind, value}
//   * errored - the name and the message of any other error, also of one in reading the call or in
//     serializing the answer
//   * lost - the reason why the worker takes no calls any more
//
// A channel keeps its order, and importing a script is synchronous, so what the page posts after a
// script finds the script's functions defined.
export default class WorkerRuntime {
  // The data layer's class (see data_layer.mjs), or null for an app without a data model. The runtime
  // entry file passes it to run().
  //
  // Made public to make tests easier
  static dataLayer = null;

  // Why the worker's code is incomplete, as text, or null as long as it's complete. The worker starts no
  // call after a script failed to load. But its processes go on, so it still handles everything else, and
  // loads the scripts that come later.
  //
  // Made public to make tests easier
  static failureReason = null;

  // Made public to make tests easier
  static handleMessage(event) {
    const message = event.data;

    switch (message.type) {
      case "connect":
        // The offset from the start is wrong when the OS clock changed, or the computer slept, while the
        // worker loaded. This one doesn't go by the OS clock. It leaves the worker behind by the time the
        // message took, or ahead by less than one step of the browser's rounding of the two clocks. Before
        // the ports, since the monotonic time of the other threads stands still for a worker that's ahead.
        ERTS.clockOffset = message.times.pageNow - performance.now();

        // The shared state can have times that the page has read, and another worker's envelope, which can
        // come before the page's first one, can be behind them.
        Threads.catchUp(message.times);

        message.ports.forEach(([peerSlot, port]) =>
          Threads.connect(Threads.ownSlot, peerSlot, port),
        );

        // Before this, only the page's code was defined, whose atoms the other threads have, and there
        // was no port to tell them anything over.
        SharedState.install();
        break;

      case "start":
        $.#start(message);
        break;
    }
  }

  static run(dataLayer) {
    $.dataLayer = dataLayer;

    Threads.handlers.call = $.#call;
    Threads.handlers.entry = $.#applyEntry;

    globalThis.addEventListener("message", $.handleMessage);
  }

  // Runs the call and returns its answer, without the id.
  static async #answer(serializedCall) {
    try {
      const [module, fun, args] = Type.tupleToArray(
        Type.ignoringNewAtoms(() => Deserializer.deserialize(serializedCall)),
      );

      const scheduler = Interpreter.scheduler();

      // A promise when the function pauses.
      const result = await scheduler.start(
        {entry: () => scheduler.apply(module, fun, args)},
        [],
      );

      return {type: "result", result: Serializer.serialize(result, "client")};
    } catch (error) {
      return $.#errorAnswer(error);
    }
  }

  static #applyEntry(entry) {
    switch (entry.kind) {
      case "assets":
        AssetPathRegistry.populate(entry.assetManifest);
        break;

      case "forget":
        entry.digests.forEach((digest) =>
          ScriptRegistry.dropDefineFunction(digest),
        );
        break;

      case "load":
        $.#loadScript(entry.script);
        break;

      case "rules":
        $.dataLayer.enforceRules(entry.frame);
        break;

      case "slot":
        Threads.setSlotState(entry.slot, entry.state);
        break;

      default:
        SharedState.applyEntry(entry);
        break;
    }
  }

  // Never rejects, so every call gets an answer.
  static async #call({call, id}) {
    const answer =
      $.failureReason === null
        ? await $.#answer(call)
        : {type: "lost", reason: $.failureReason};

    Threads.post(0, {type: "callAnswer", id: id, answer: answer});
  }

  // The stacktrace stays here, so the struct is sent when there is one: the one of a missing function
  // has the module, function and arity, which are otherwise only in the stacktrace. A throw or an exit
  // has no struct.
  static #errorAnswer(error) {
    if (!HologramBoxedError.is(error)) {
      return {type: "errored", ...Utils.jsErrorParts(error)};
    }

    try {
      const value = error.struct ?? error.value;

      return {
        type: "raised",
        error: Serializer.serialize(Type.tuple([error.kind, value]), "client"),
      };
    } catch (answerError) {
      // The value can't be serialized. Reading the struct doesn't raise, as the scheduler builds an
      // error's report before it lets the error out, and that works the struct out, in its raw form
      // when normalizing the reason raises.
      return {type: "errored", ...Utils.jsErrorParts(answerError)};
    }
  }

  // Calls the function, and when it raises, tells the page that the worker failed, with the digests of
  // the scripts that the function loads. The message goes to post, which sends it the way that fits the
  // caller, see the header. Returns whether the function went through.
  static #failOnError(digests, fun, post) {
    try {
      fun();
      return true;
    } catch (error) {
      $.failureReason = $.#describeFailure(error);

      post({
        type: "failed",
        digests: digests,
        reason: $.failureReason,
      });

      return false;
    }
  }

  // The same for a step of the start, when the worker has no ports yet.
  static #failStartOnError(digests, fun) {
    return $.#failOnError(digests, fun, (message) =>
      globalThis.postMessage(message),
    );
  }

  // The text of an error in loading the worker's code. Never throws, since the page would then count the
  // worker as live. A boxed error's own message isn't used, as it ends with a heading for the JS frames
  // that a browser prints below it.
  static #describeFailure(error) {
    if (HologramBoxedError.is(error)) {
      try {
        return `** (${error.type}) ${error.text}`;
      } catch {
        // An exit signal sent by the code that works out the text is thrown on.
        return "an Elixir error whose message can't be worked out";
      }
    }

    const {name, message} = Utils.jsErrorParts(error);

    return `${name}: ${message}`;
  }

  // Imports the scripts, each given as {digest, path}, and defines their functions. A script can't tell
  // its digest without a document, so what the scripts left behind is matched with them by order.
  static #importAndDefine(scripts) {
    if (scripts.length === 0) {
      return;
    }

    // An earlier import that failed can have left some of its scripts here.
    globalThis.Hologram.pendingScripts = [];

    $.#importScripts(scripts.map(({path}) => path));

    const pendingScripts = globalThis.Hologram.pendingScripts;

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

  static #importScripts(paths) {
    globalThis.importScripts(
      ...paths.map((path) => TrustedTypes.scriptUrl(path)),
    );
  }

  // Loads an outdated script, or goes on without it when it can't be imported or its definitions raise.
  // Its file can be gone, as it can be of a build that the server no longer has.
  static #loadOutdatedScript(script) {
    try {
      $.#runOrImport(script);
    } catch {
      // The worker then lacks functions that the page still has, until the page defines the script again
      // and the worker tries to load it once more.
    }
  }

  // Loads a script the page has just defined.
  static #loadScript(script) {
    if (script.isOutdated) {
      $.#loadOutdatedScript(script);
    } else {
      $.#failOnError(
        [script.digest],
        () => $.#runOrImport(script),
        (message) => Threads.post(0, message, Threads.ownSlot),
      );
    }
  }

  // Loads the scripts the page had loaded when it started the worker, in runs of neighbours with the
  // same isOutdated, and returns whether the worker has all the current ones.
  static #loadStartScripts(scripts) {
    for (const run of $.#splitIntoRuns(scripts)) {
      if (run[0].isOutdated) {
        run.forEach((script) => $.#loadOutdatedScript(script));
        continue;
      }

      const digests = run.map(({digest}) => digest);

      if (!$.#failStartOnError(digests, () => $.#importAndDefine(run))) {
        return false;
      }
    }

    return true;
  }

  // Everything that comes before the page's scripts.
  static #prepare({
    assetManifest,
    clientCreation,
    clockOrigin,
    localTermHashSeed,
    maxSize,
    sharedState,
    slot,
    threads,
    timeOffset,
  }) {
    // First, since the functions defined below can make identifiers and read the clock.
    Threads.ownSlot = slot;
    Threads.restore(threads);
    ERTS.workerPool.maxSize = maxSize;
    NodeTable.clientCreation = clientCreation;
    ERTS.localTermHashSeed = localTermHashSeed;
    ERTS.keptTimeOffset = timeOffset;

    $.#setClockOffset(clockOrigin);

    globalThis.Hologram.assetManifest = assetManifest;

    // Before the data layer's set-up, which defines the struct functions of the model's entity types.
    // The runtime of a build without a data layer sets the constants to null itself.
    if (globalThis.Hologram.sync === undefined) {
      $.#importScripts([assetManifest["hologram/data-model.js"]]);
      PageCode.definePendingDataModel();
    }

    // Before the scripts, so that a script's own functions replace them, as on the page.
    PortedFunctions.define();
    $.dataLayer?.prepareRuntime();

    // There are none in an app without a data layer.
    sharedState.rules.forEach((frame) => $.dataLayer.enforceRules(frame));

    AssetPathRegistry.populate(assetManifest);
    SharedState.restore(sharedState);
  }

  // Defines the script's functions with the function the worker kept for it, without an import, or
  // imports the script when there is none.
  static #runOrImport(script) {
    // An earlier import that failed can have left its script here.
    globalThis.Hologram.pendingScripts = [];

    if (ScriptRegistry.runAgain(script.digest)) {
      PageCode.definePendingScripts();
    } else {
      $.#importAndDefine([script]);
    }
  }

  // Puts the worker's monotonic time in step with the page's until the connect message, since the scripts
  // can read it. The page works out its clockOrigin the same way when it posts the message. The difference
  // between the two performance.timeOrigin values would be wrong for a worker started after a sleep or a
  // change of the OS clock: browsers set timeOrigin from the OS clock once, when the page or worker starts.
  //
  // Date.now() is read first, so that a pause between the two clocks leaves the worker behind and not
  // ahead, as in WorkerPool.
  static #setClockOffset(clockOrigin) {
    ERTS.clockOffset = Date.now() - performance.now() - clockOrigin;
  }

  // Splits the scripts, in order, into arrays of neighbours with the same isOutdated.
  static #splitIntoRuns(scripts) {
    const runs = [];

    for (const script of scripts) {
      const run = runs.at(-1);

      if (run?.[0].isOutdated === script.isOutdated) {
        run.push(script);
      } else {
        runs.push([script]);
      }
    }

    return runs;
  }

  static #start(message) {
    if (
      $.#failStartOnError([], () => $.#prepare(message)) &&
      $.#loadStartScripts(message.scripts)
    ) {
      globalThis.postMessage({type: "ready"});
    }
  }
}

const $ = WorkerRuntime;
