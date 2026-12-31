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
import Serializer from "../serializer.mjs";
import TrustedTypes from "../trusted_types.mjs";
import Type from "../type.mjs";
import Utils from "../utils.mjs";

// Runs the runtime in a web worker, which has no document and mounts no page. The page tells it what
// to do with messages, plain objects with a type:
//
//   * start - the page's values, and the scripts it has loaded so far. Always the first message
//   * load - a script the page has loaded since
//   * release - the digests of scripts that a live reload rebuilt or deleted
//   * assets - the asset manifest, after a live reload of the CSS
//   * call - a function to run, as the serialized tuple {module, function, args}, and the call's id
//
// The worker answers start with ready, and an error in start or load with failed, which has the reason
// as text, the digests of the scripts it was loading, none when the error came before them, and the ids
// of the calls it has started and not answered yet. It answers a call with its id and one of:
//
//   * result - what the function returned, serialized
//   * raised - what it raised, threw or exited with, as the serialized tuple {kind, value}
//   * errored - the name and the message of any other error, also of one in reading the call or in
//     serializing the answer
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
  // from there on. The calls that have started go on, and are still answered.
  //
  // Made public to make tests easier
  static hasFailed = false;

  // The ids of the calls that have started and aren't answered yet.
  //
  // Made public to make tests easier
  static startedCalls = new Set();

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

      case "call":
        $.#call(message);
        break;

      case "load":
        $.#loadScripts([message.script]);
        break;

      case "release":
        message.digests.forEach((digest) =>
          Interpreter.releaseScriptCopies(digest),
        );
        break;

      case "start":
        $.#start(message);
        break;
    }
  }

  static run(dataLayer) {
    $.dataLayer = dataLayer;

    globalThis.addEventListener("message", $.handleMessage);
  }

  // Runs the call and returns its answer, without the id.
  static async #answer(serializedCall) {
    try {
      const [module, fun, args] = Type.tupleToArray(
        Deserializer.deserialize(serializedCall),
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

  // Never rejects, so every call gets an answer.
  static async #call({call, id}) {
    $.startedCalls.add(id);

    const answer = await $.#answer(call);

    $.startedCalls.delete(id);
    globalThis.postMessage({...answer, id: id});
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
  // the scripts that the function loads. Returns whether it went through.
  static #failOnError(digests, fun) {
    try {
      fun();
      return true;
    } catch (error) {
      $.hasFailed = true;

      globalThis.postMessage({
        type: "failed",
        digests: digests,
        reason: $.#failureReason(error),
        startedCalls: [...$.startedCalls],
      });

      return false;
    }
  }

  // The text of an error in loading the worker's code. Never throws, since the page would then count the
  // worker as live. A boxed error's own message isn't used, as it ends with a heading for the JS frames
  // that a browser prints below it.
  static #failureReason(error) {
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

  static #importScripts(paths) {
    globalThis.importScripts(
      ...paths.map((path) => TrustedTypes.scriptUrl(path)),
    );
  }

  // Returns whether the scripts were loaded.
  static #loadScripts(scripts) {
    return $.#failOnError(
      scripts.map(({digest}) => digest),
      () => $.#importAndDefine(scripts),
    );
  }

  // Everything that comes before the page's scripts.
  static #prepare({
    assetManifest,
    clientCreation,
    clockOrigin,
    localTermHashSeed,
    timeOffset,
  }) {
    // First, since the functions defined below can make identifiers and read the clock.
    NodeTable.clientCreation = clientCreation;
    ERTS.localTermHashSeed = localTermHashSeed;
    ERTS.keptTimeOffset = timeOffset;

    // The page works out its clockOrigin the same way when it posts the message. The difference between
    // the two performance.timeOrigin values would be wrong for a worker started after a sleep or a
    // change of the OS clock: browsers set timeOrigin from the OS clock once, when the page or worker
    // starts.
    ERTS.clockOffset = Date.now() - performance.now() - clockOrigin;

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
  }

  static #start(message) {
    if (
      $.#failOnError([], () => $.#prepare(message)) &&
      $.#loadScripts(message.scripts)
    ) {
      globalThis.postMessage({type: "ready"});
    }
  }
}

const $ = WorkerRuntime;
