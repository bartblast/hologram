"use strict";

import App from "./app.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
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
// The registry holds the statuses and the promises waiting for them (see whenLoaded), and nothing
// else. It knows no page, no epoch and no action: Hologram decides what waits for which script.
export default class ScriptRegistry {
  // Made public to make tests easier
  static statuses = new Map();

  // Made public to make tests easier
  // The promises still waiting for scripts, each with the digests it waits for.
  static waiters = [];

  // Made public to make tests easier
  // The scripts requested and not loaded or failed yet, each with the path it was requested from
  // and the function its caller gave to hear of its failure (see request).
  static failureHandlers = new Map();

  // Defines the functions of every script that ran since the last call, with the given deps, and
  // marks those scripts loaded. Returns their digests, in the order the scripts ran. A script
  // whose definitions raise is marked failed once they all are defined, and the scripts after it
  // are still defined. The first error raised is raised again then, so that it still surfaces as
  // an uncaught error, and what reporting the failures raises (see markFailed) is raised after it,
  // each in a task of its own, so that none hides another.
  static defineLoaded(deps) {
    const pendingScripts = globalThis.Hologram.pendingScripts ?? [];
    globalThis.Hologram.pendingScripts = [];

    const errors = [];
    const failedDigests = [];

    for (const {define, digest} of pendingScripts) {
      try {
        define(deps);
        $.statuses.set(digest, "loaded");
        $.failureHandlers.delete(digest);
      } catch (error) {
        $.statuses.set(digest, "failed");
        errors.push(error);
        failedDigests.push(digest);
      }
    }

    $.#resolveWaiters();

    for (const digest of failedDigests) {
      try {
        $.markFailed(digest, "Failed to define script");
      } catch (reportError) {
        setTimeout(() => {
          throw reportError;
        });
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

  // Marks the script with the given digest failed, rejects the promises waiting for it, and
  // reports the failure, with the given reason, to the caller that requested the script, once (see
  // request). The report happens as the script fails, while what its caller waits for still is.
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

  // Marks the scripts with the given digests requested, unless they have a status already. For the
  // scripts the document carries as script elements from the start.
  static markRequested(digests) {
    for (const digest of digests) {
      if (!$.statuses.has(digest)) {
        $.statuses.set(digest, "requested");
      }
    }
  }

  // Fetches the given scripts, each given as {digest, path}, unless they are requested or loaded
  // already. A script that failed is fetched again: a new need for it is a new attempt.
  //
  // A script fails when it can't be fetched, when it ran without announcing itself, as a script
  // with a syntax error does (see markFailedUnlessAnnounced), and when its definitions raised (see
  // defineLoaded). Without the failure path a script that never loads would leave whatever waits
  // for it waiting in silence: the given function, called with the digest when the script fails
  // (see markFailed), is what lets the caller stop waiting. It answers true when the failure is
  // one its caller is prepared for, and the failure is then not raised.
  //
  // Raising the failure does not reach whoever asked for the script, since the failure comes off
  // the event loop. It surfaces as an uncaught error instead, which is what the console and the
  // feature tests read.
  static request(scripts, onFailure) {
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

      $.failureHandlers.set(digest, {onFailure: onFailure, path: path});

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

  // Rejects the promises waiting for the script with the given digest, and forgets them.
  static #rejectWaiters(digest) {
    const [rejectedWaiters, otherWaiters] = $.#splitWaiters((waiter) =>
      waiter.digests.includes(digest),
    );

    $.waiters = otherWaiters;
    rejectedWaiters.forEach((waiter) => waiter.reject(digest));
  }

  // Reports the failure of the script with the given digest to the caller that requested it, and
  // forgets the caller, so that a failure is reported once. Raises it unless the caller answers
  // that it was prepared for it.
  static #reportFailure(digest, reason) {
    const handler = $.failureHandlers.get(digest);

    if (handler === undefined) {
      return;
    }

    $.failureHandlers.delete(digest);

    if (handler.onFailure(digest) === true) {
      return;
    }

    throw new HologramRuntimeError(`${reason}: ${handler.path}`);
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
