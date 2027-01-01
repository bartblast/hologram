"use strict";

import App from "./app.mjs";
import Bitstring from "./bitstring.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Interpreter from "./interpreter.mjs";
import ScriptEvaluator from "./script_evaluator.mjs";
import TrustedTypes from "./trusted_types.mjs";
import Type from "./type.mjs";
import scriptDeps from "./script_deps.mjs";

// The functions that only error reporting needs. They're in a script of their own, the error bundle
// (see Hologram.Compiler.build_error_bundle_js/4), which leaves them in
// globalThis.Hologram.pendingErrorCode. Until the first error needs one of them, the runtime has a
// stub for each.
export default class ErrorCode {
  // Whether the blocking request was sent. It's sent only once.
  //
  // Made public to make tests easier
  static isRequested = false;

  // Made public to make tests easier
  static isPreloading = false;

  // Whether the functions are "defined", or an error "failed" to get them. A script that arrives after
  // such a failure is still used.
  //
  // Made public to make tests easier
  static status = null;

  // The stubs, to tell them from the functions that replace them.
  static #stubs = new WeakSet();

  // Defines the functions, unless they're defined already, and tells whether they are. When the
  // script isn't there yet, it's loaded with a blocking request, since the error that needs it can't
  // wait. When that fails, nothing is thrown: the errors are reported with less detail.
  static define() {
    if ($.status === "defined") return true;

    if (globalThis.Hologram.pendingErrorCode === undefined && !$.isRequested) {
      $.#load();
    }

    const defineFunctions = globalThis.Hologram.pendingErrorCode;

    if (defineFunctions === undefined) {
      if ($.status !== "failed") {
        $.status = "failed";

        console.warn(
          "Hologram: the code for error messages couldn't be loaded, so they can be less detailed than on the server",
        );
      }

      return false;
    }

    // The slot is cleared last, so that when the definitions overflow the JS stack, the next error
    // runs them again.
    defineFunctions(scriptDeps());
    delete globalThis.Hologram.pendingErrorCode;
    $.status = "defined";

    return true;
  }

  // Puts a stub in place of each given function. They're given by the atom text of their module, as
  // "<fun>/<arity>", or "<fun>@async/<arity>" for the waiting copy of an Erlang function. The
  // definition of a function replaces its stub.
  static defineStubs(functionsByModule) {
    for (const [moduleExName, keys] of Object.entries(functionsByModule)) {
      const moduleJsName = Interpreter.moduleJsName(moduleExName);

      Interpreter.maybeInitModuleProxy(moduleExName, moduleJsName, "erlang");

      const moduleProxy = globalThis[moduleJsName];

      for (const key of keys) {
        const separatorIndex = key.lastIndexOf("/");
        const name = key.slice(0, separatorIndex);
        const arity = Number(key.slice(separatorIndex + 1));

        moduleProxy[key] = $.#buildStub(moduleExName, moduleProxy, key, arity);

        if (name.endsWith("@async")) continue;

        moduleProxy.__exports__.add(key);
        Type.atom(name);

        // Waiting code calls any function of an Elixir module by this key.
        if (moduleExName.startsWith("Elixir.")) {
          const waitingKey = `${name}@async/${arity}`;

          moduleProxy[waitingKey] = $.#buildStub(
            moduleExName,
            moduleProxy,
            waitingKey,
            arity,
          );
        }
      }
    }
  }

  // Fetches the script ahead of the first error, at low priority, unless it's there or on its way. A
  // failure is silent, as the first error tries again. So is a document that enforces Trusted Types and
  // refuses the runtime's policy, where setting the script's URL throws: the page must work on.
  static preload() {
    const path = $.#path();

    if (
      $.status === "defined" ||
      $.isPreloading ||
      globalThis.Hologram.pendingErrorCode !== undefined ||
      path === undefined
    ) {
      return;
    }

    $.isPreloading = true;

    const script = document.createElement("script");

    try {
      script.src = TrustedTypes.scriptUrl(path);
    } catch {
      $.isPreloading = false;
      return;
    }

    script.async = true;
    script.fetchPriority = "low";

    if (App.cspNonce !== null) {
      script.nonce = App.cspNonce;
    }

    script.onerror = () => {
      $.isPreloading = false;
    };

    script.onload = () => {
      $.isPreloading = false;

      // A blocking request was faster, and this script filled the slot again.
      if ($.status === "defined") {
        delete globalThis.Hologram.pendingErrorCode;
      }
    };

    document.head.appendChild(script);

    // The script keeps loading without its element, which would otherwise stay among the page's own.
    script.remove();
  }

  // What a stub gives when the functions can't be loaded. Rescuing an error, reading its message and
  // reporting it still work then, on the raw form of the error (see HologramBoxedError) and the
  // message/1 of its own module. Nothing else does. A throw or an exit of the app's code that runs
  // meanwhile leaves the stub, as it leaves the function (see HologramBoxedError.leavesStub()).
  static #answerWithoutCode(moduleExName, functionArityStr, args) {
    if (
      moduleExName === "Elixir.Exception" &&
      ["blame/3", "normalize/3"].includes(functionArityStr)
    ) {
      const [kind, payload, stacktrace] = args;

      const normalized =
        Type.atomText(kind) === "error"
          ? HologramBoxedError.rawStruct(payload, stacktrace)
          : payload;

      return functionArityStr === "blame/3"
        ? Type.tuple([normalized, stacktrace])
        : normalized;
    }

    if (functionArityStr === "message/1" && Type.isException(args[0])) {
      return moduleExName === "Elixir.Exception"
        ? $.#exceptionMessage(args[0])
        : Bitstring.fromText(HologramBoxedError.rawMessage(args[0]));
    }

    throw new HologramRuntimeError(
      `${moduleExName.replace(/^Elixir\./, "")}.${functionArityStr} can't be called, because the code for error messages couldn't be loaded`,
    );
  }

  // The stub adds no call stack frame, as the function it calls adds its own. Its entry block does
  // for pausable code what the stub does for JS code (see Interpreter.definePausableFunction()).
  static #buildStub(moduleExName, moduleProxy, key, arity) {
    const functionArityStr = key.replace(/@async(?=\/\d+$)/, "");

    // The function that replaced the stub, or null when there's none. Without the script, a page can
    // still have a copy of the function, but not of its waiting copy, which the function stands for
    // then (see Interpreter.waitingFunction()).
    const definedFunction = () => {
      const fun = moduleProxy[$.define() ? key : functionArityStr];

      return $.#stubs.has(fun) ? null : fun;
    };

    const answer = (args) =>
      $.#answerWithoutCode(moduleExName, functionArityStr, args);

    const stub = (...args) => {
      const fun = definedFunction();

      return fun === null ? answer(args) : fun(...args);
    };

    stub.entry = () => {
      const {state} = Interpreter.scheduler();
      const args = state.x.slice(0, arity);
      const fun = definedFunction();

      if (fun?.entry !== undefined) {
        // The registers aren't kept across the definitions.
        args.forEach((arg, index) => (state.x[index] = arg));

        return fun.entry;
      }

      state.x[0] = fun === null ? answer(args) : fun(...args);

      return state.stack.pop();
    };

    $.#stubs.add(stub);

    return stub;
  }

  // What the stub of Exception.message/1 gives: the message that the exception's own module builds, or
  // the raw message when its message/1 isn't on the page or fails. The raw message names the failure,
  // which is a raised error, a JS error or a result that isn't a string. A throw or an exit is let out.
  static #exceptionMessage(struct) {
    const alias = Type.mapGet(struct, Type.atom("__struct__"));
    const moduleProxy = Interpreter.moduleProxy(alias);
    let failure = null;

    if (
      moduleProxy !== undefined &&
      Object.hasOwn(moduleProxy, "message/1") &&
      !$.#stubs.has(moduleProxy["message/1"])
    ) {
      try {
        const message = moduleProxy["message/1"](struct);

        if (Type.isBinary(message)) return message;

        failure = {returned: message};
      } catch (error) {
        if (HologramBoxedError.leavesStub(error)) throw error;

        failure = {error};
      }
    }

    return Bitstring.fromText(HologramBoxedError.rawMessage(struct, failure));
  }

  // Loads the script with a blocking request and runs it. An answer that isn't the script, like an
  // HTML page after a deploy, leaves the slot empty, as a failed request does. So does an error raised
  // before the boot data gave the script's path, but the next error can still send the request then.
  static #load() {
    const path = $.#path();

    if (path === undefined) return;

    $.isRequested = true;

    try {
      // A web worker has no document to run the script in, but it can import one, which blocks too.
      if (globalThis.document === undefined) {
        globalThis.importScripts(TrustedTypes.scriptUrl(path));
        return;
      }

      const request = new XMLHttpRequest();
      request.open("GET", path, false);
      request.send();

      if (request.status === 200) {
        ScriptEvaluator.run(request.responseText);
      }
    } catch (error) {
      // An overflow of the JS stack, which Firefox reports with an InternalError, tells nothing about
      // the script, so the next error tries again.
      if (error instanceof RangeError || error?.name === "InternalError") {
        $.isRequested = false;
        throw error;
      }

      // For any other error, the empty slot tells that the script isn't loaded.
    }
  }

  static #path() {
    return globalThis.Hologram.assetManifest?.["hologram/runtime-errors.js"];
  }
}

const $ = ErrorCode;
