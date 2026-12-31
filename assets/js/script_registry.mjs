"use strict";

import App from "./app.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Interpreter from "./interpreter.mjs";
import TrustedTypes from "./trusted_types.mjs";

// The script files the document runs besides the runtime, page bundles and chunks alike, each
// named by the digest of its content and each with a status: "requested" once the document holds
// a script element for it, "loaded" once its functions are defined, "failed" when it could not be
// fetched, could not run or its functions could not be defined.
//
// A script does not define its functions when it runs: it leaves them in
// globalThis.Hologram.pendingScripts with its digest and dispatches hologram:scriptLoaded, since it
// can run before the runtime does. The registry defines them when it is asked to.
//
// The registry holds the statuses, the promises waiting for them (see whenLoaded), the paths a
// script is reported with (see loadHandler and markFailed), what is reported already and which
// scripts said they hold code that pages share (see isSharedPageCode), and nothing else. It knows no
// page, no epoch and no action: Hologram decides what waits for which script.
export default class ScriptRegistry {
  // Made public to make tests easier
  static statuses = new Map();

  // Made public to make tests easier
  // The promises still waiting for scripts, each with the digests it waits for.
  static waiters = [];

  // The function that hears of every failure of a script with a path (see markFailed), set once by
  // the runtime. It answers true when the failure is one the runtime is prepared for, and the
  // failure is then not raised.
  static failureHandler = null;

  // The function that hears of every requested script whose functions were defined, given as
  // {digest, path}, in the order they were defined and before the promises waiting for it resolve. Set
  // once by the runtime of a page with a worker pool, and null otherwise. A script is reported once,
  // also when it runs again or is requested again.
  static loadHandler = null;

  // Made public to make tests easier
  // The path each script was last requested from (see markRequested and request), which a load or a
  // failure is reported with. Kept after a failure, since another tool's copy of the script element
  // can still define the script then.
  static paths = new Map();

  // Made public to make tests easier
  // The digests of the scripts whose load was reported (see loadHandler). Not told from the
  // statuses, since a loaded script can be marked failed later.
  static reportedLoads = new Set();

  // Made public to make tests easier
  // The digests of the scripts whose last request neither loaded nor had its failure reported yet
  // (see markFailed).
  static unsettledRequests = new Set();

  // Made public to make tests easier
  // The digests of the scripts that announced themselves as code that pages share.
  static sharedPageCodeDigests = new Set();

  // Defines the functions of every script that ran since the last call, with the given deps, and
  // marks those scripts loaded. Returns their digests, in the order the scripts ran. A script
  // whose definitions raise is marked failed once they all are defined, and the scripts after it
  // are still defined. The first error raised is raised again then, so that it still surfaces as
  // an uncaught error, and the failures are reported (see markFailed) before it is.
  //
  // A script whose functions one run of it defined stays loaded when another run of it raises, as
  // when another tool adds a second copy of its script element: its functions are defined.
  static defineLoaded(deps) {
    const pendingScripts = globalThis.Hologram.pendingScripts ?? [];
    globalThis.Hologram.pendingScripts = [];

    const errors = [];
    const failedDigests = [];

    for (const {define, digest, isSharedPageCode} of pendingScripts) {
      if (isSharedPageCode) {
        $.sharedPageCodeDigests.add(digest);
      }

      // The code table reads it, to tell when a script defines its modules (see erts/code_table.mjs).
      Interpreter.definingScriptDigest = digest;

      try {
        define(deps);
        $.statuses.set(digest, "loaded");
        $.#reportLoad(digest);
      } catch (error) {
        errors.push(error);

        if ($.statuses.get(digest) !== "loaded") {
          $.statuses.set(digest, "failed");
          failedDigests.push(digest);
        }
      } finally {
        Interpreter.definingScriptDigest = null;
      }
    }

    $.#resolveWaiters();

    for (const digest of new Set(failedDigests)) {
      if ($.statuses.get(digest) === "failed") {
        $.markFailed(digest, "Failed to define script");
      }
    }

    if (errors.length > 0) {
      throw errors[0];
    }

    return pendingScripts.map(({digest}) => digest);
  }

  // Whether any of the scripts with the given digests has failed.
  static hasFailed(digests) {
    return digests.some((digest) => $.statuses.get(digest) === "failed");
  }

  // Whether every script with the given digests has its functions defined.
  static isLoaded(digests) {
    return digests.every((digest) => $.statuses.get(digest) === "loaded");
  }

  // Whether the script with the given digest ran and said that it holds code that pages share,
  // rather than code of struct types or of a single page.
  static isSharedPageCode(digest) {
    return $.sharedPageCodeDigests.has(digest);
  }

  // Marks the script with the given digest failed, rejects the promises waiting for it, and
  // reports the failure, with the given reason, once per request of the script, unless the script
  // loaded since that request (see failureHandler). The report happens as the script fails, while
  // what waits for it still does.
  //
  // A failure the handler isn't prepared for is raised outside the current call, so that it reaches
  // the console without cutting short the caller, which can be marking other scripts failed.
  static markFailed(digest, reason = "Failed to load script") {
    $.statuses.set(digest, "failed");
    $.#rejectWaiters(digest);
    $.#reportFailure(digest, reason);
  }

  // Marks the script with the given digest failed when it ran without announcing itself: it is
  // neither loaded nor failed, and not waiting to be defined. Called once its script element's load
  // event has fired, which happens after the script ran, also when it raised before announcing
  // itself, and which is all a script that can't run gives to go on.
  static markFailedUnlessAnnounced(digest) {
    if ($.#ranUnannounced(digest)) {
      $.markFailed(digest, "Failed to run script");
    }
  }

  // Marks the given scripts, each given as {digest, path}, requested, unless they have a status
  // already. For the scripts the document carries as script elements from the start.
  static markRequested(scripts) {
    for (const {digest, path} of scripts) {
      if (!$.statuses.has(digest)) {
        $.statuses.set(digest, "requested");
        $.#recordRequest(digest, path);
      }
    }
  }

  // Fetches the given scripts, each given as {digest, path}, unless they are requested or loaded
  // already. A script that failed is fetched again: a new need for it is a new attempt.
  //
  // A script fails when it can't be fetched, when it ran without announcing itself, as a script
  // with a syntax error does (see markFailedUnlessAnnounced), and when its definitions raised (see
  // defineLoaded). Without the failure path a script that never loads would leave whatever waits
  // for it waiting in silence: the failure handler, called with the digest when the script fails
  // (see markFailed), is what lets the runtime stop waiting.
  //
  // Raising the failure does not reach whoever asked for the script, since the failure comes off
  // the event loop. It surfaces as an uncaught error instead, which is what the console and the
  // feature tests read.
  static request(scripts) {
    for (const {digest, path} of scripts) {
      const status = $.statuses.get(digest);

      if (status === "requested" || status === "loaded") {
        continue;
      }

      $.statuses.set(digest, "requested");

      const script = document.createElement("script");

      script.src = TrustedTypes.scriptUrl(path);
      script.async = true;
      script.fetchPriority = "high";

      // Trusted through 'strict-dynamic' already, since the runtime creating it is. The nonce keeps
      // it loading under a policy that names the nonce alone.
      if (App.cspNonce !== null) {
        script.nonce = App.cspNonce;
      }

      $.#recordRequest(digest, path);

      script.onerror = () => $.markFailed(digest, "Failed to load script");
      script.onload = () => $.markFailedUnlessAnnounced(digest);

      document.head.appendChild(script);
    }
  }

  // Returns a promise that resolves once every script with the given digests is loaded, and
  // rejects with the digest of the first of them that fails to load. It is settled already when
  // the scripts are loaded, or when one of them has failed and was not requested again.
  static whenLoaded(digests) {
    if ($.isLoaded(digests)) {
      return Promise.resolve();
    }

    const failedDigest = digests.find(
      (digest) => $.statuses.get(digest) === "failed",
    );

    if (failedDigest !== undefined) {
      return Promise.reject(failedDigest);
    }

    return new Promise((resolve, reject) => {
      $.waiters.push({digests: digests, reject: reject, resolve: resolve});
    });
  }

  // Whether the script with the given digest is neither loaded nor failed, and not waiting to be
  // defined (see markFailedUnlessAnnounced).
  static #ranUnannounced(digest) {
    const status = $.statuses.get(digest);
    const pendingScripts = globalThis.Hologram.pendingScripts ?? [];

    return (
      status !== "loaded" &&
      status !== "failed" &&
      !pendingScripts.some((pendingScript) => pendingScript.digest === digest)
    );
  }

  // Records a request of the script with the given digest from the given path.
  static #recordRequest(digest, path) {
    $.paths.set(digest, path);
    $.unsettledRequests.add(digest);
  }

  // Rejects the promises waiting for the script with the given digest, and forgets them.
  static #rejectWaiters(digest) {
    const [rejectedWaiters, otherWaiters] = $.#splitWaiters((waiter) =>
      waiter.digests.includes(digest),
    );

    $.waiters = otherWaiters;
    rejectedWaiters.forEach((waiter) => waiter.reject(digest));
  }

  // Reports the failure of the script with the given digest to the failure handler, once per request
  // of the script. Raises it, in a microtask of its own, unless the handler answers that the runtime
  // was prepared for it.
  static #reportFailure(digest, reason) {
    if (!$.unsettledRequests.delete(digest)) {
      return;
    }

    if ($.failureHandler?.(digest) === true) {
      return;
    }

    const error = new HologramRuntimeError(`${reason}: ${$.paths.get(digest)}`);

    queueMicrotask(() => {
      throw error;
    });
  }

  // Reports the script with the given digest to the load handler, once, also when it runs again. A
  // script that was never requested has no path to report.
  static #reportLoad(digest) {
    $.unsettledRequests.delete(digest);

    const path = $.paths.get(digest);

    if (path === undefined || $.reportedLoads.has(digest)) {
      return;
    }

    $.reportedLoads.add(digest);
    $.loadHandler?.({digest: digest, path: path});
  }

  // Resolves the promises whose scripts are all loaded, and forgets them.
  static #resolveWaiters() {
    const [resolvedWaiters, otherWaiters] = $.#splitWaiters((waiter) =>
      $.isLoaded(waiter.digests),
    );

    $.waiters = otherWaiters;
    resolvedWaiters.forEach((waiter) => waiter.resolve());
  }

  // The waiters the given function holds for, and the rest.
  static #splitWaiters(predicate) {
    return [
      $.waiters.filter((waiter) => predicate(waiter)),
      $.waiters.filter((waiter) => !predicate(waiter)),
    ];
  }
}

const $ = ScriptRegistry;
