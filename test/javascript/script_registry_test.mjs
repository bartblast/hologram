"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import TrustedTypes from "../../assets/js/trusted_types.mjs";

defineRuntimeGlobals();

describe("ScriptRegistry", () => {
  const deps = {dep: "dep"};

  const requestedScripts = () =>
    Array.from(document.head.querySelectorAll("script[src^='/hologram/']"));

  beforeEach(() => {
    ScriptRegistry.failureHandlers.clear();
    ScriptRegistry.statuses.clear();
    ScriptRegistry.waiters = [];
    delete globalThis.Hologram.pendingScripts;
  });

  afterEach(() => {
    ScriptRegistry.failureHandlers.clear();
    ScriptRegistry.statuses.clear();
    ScriptRegistry.waiters = [];
    delete globalThis.Hologram.pendingScripts;
    requestedScripts().forEach((script) => script.remove());
  });

  describe("defineLoaded()", () => {
    it("calls each script's define with the deps, in the order the scripts ran", () => {
      const calls = [];

      globalThis.Hologram.pendingScripts = [
        {define: (arg) => calls.push(["AAAAAAAA", arg]), digest: "AAAAAAAA"},
        {define: (arg) => calls.push(["BBBBBBBB", arg]), digest: "BBBBBBBB"},
      ];

      ScriptRegistry.defineLoaded(deps);

      assert.deepStrictEqual(calls, [
        ["AAAAAAAA", deps],
        ["BBBBBBBB", deps],
      ]);
    });

    it("leaves no script pending", () => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "AAAAAAAA"},
      ];

      ScriptRegistry.defineLoaded(deps);

      assert.deepStrictEqual(globalThis.Hologram.pendingScripts, []);
    });

    it("marks the scripts loaded", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "requested");

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "AAAAAAAA"},
        {define: () => null, digest: "BBBBBBBB"},
      ];

      ScriptRegistry.defineLoaded(deps);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
        ["BBBBBBBB", "loaded"],
      ]);
    });

    it("returns no digest when no script ran", () => {
      assert.deepStrictEqual(ScriptRegistry.defineLoaded(deps), []);
      assert.deepStrictEqual(globalThis.Hologram.pendingScripts, []);
    });

    it("returns the digests of the scripts, in the order the scripts ran", () => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "BBBBBBBB"},
        {define: () => null, digest: "AAAAAAAA"},
      ];

      assert.deepStrictEqual(ScriptRegistry.defineLoaded(deps), [
        "BBBBBBBB",
        "AAAAAAAA",
      ]);
    });

    it("marks a script whose definitions raise failed, defines the scripts after it and raises the first error once they are", async () => {
      const calls = [];
      const errorA = new Error("my error A");
      const errorC = new Error("my error C");

      globalThis.Hologram.pendingScripts = [
        {
          define: () => {
            throw errorA;
          },
          digest: "AAAAAAAA",
        },
        {define: () => calls.push("BBBBBBBB"), digest: "BBBBBBBB"},
        {
          define: () => {
            throw errorC;
          },
          digest: "CCCCCCCC",
        },
      ];

      const promiseA = ScriptRegistry.whenLoaded(["AAAAAAAA"]);
      const promiseB = ScriptRegistry.whenLoaded(["BBBBBBBB"]);

      assert.throws(() => ScriptRegistry.defineLoaded(deps), errorA);

      assert.deepStrictEqual(calls, ["BBBBBBBB"]);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
        ["BBBBBBBB", "loaded"],
        ["CCCCCCCC", "failed"],
      ]);

      assert.deepStrictEqual(globalThis.Hologram.pendingScripts, []);

      let rejectedWith = null;

      try {
        await promiseA;
      } catch (digest) {
        rejectedWith = digest;
      }

      assert.equal(rejectedWith, "AAAAAAAA");

      await promiseB;
    });
  });

  describe("hasFailed()", () => {
    beforeEach(() => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "requested");
      ScriptRegistry.statuses.set("CCCCCCCC", "failed");
    });

    it("a failed script among the given ones", () => {
      assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA", "CCCCCCCC"]));
    });

    it("no failed script among the given ones", () => {
      assert.isFalse(
        ScriptRegistry.hasFailed(["AAAAAAAA", "BBBBBBBB", "DDDDDDDD"]),
      );
    });

    it("no script given", () => {
      assert.isFalse(ScriptRegistry.hasFailed([]));
    });
  });

  describe("isLoaded()", () => {
    beforeEach(() => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "loaded");
      ScriptRegistry.statuses.set("CCCCCCCC", "requested");
      ScriptRegistry.statuses.set("DDDDDDDD", "failed");
    });

    it("a failed script among the given ones", () => {
      assert.isFalse(ScriptRegistry.isLoaded(["AAAAAAAA", "DDDDDDDD"]));
    });

    it("a requested script among the given ones", () => {
      assert.isFalse(ScriptRegistry.isLoaded(["AAAAAAAA", "CCCCCCCC"]));
    });

    it("a script with no status among the given ones", () => {
      assert.isFalse(ScriptRegistry.isLoaded(["AAAAAAAA", "EEEEEEEE"]));
    });

    it("every given script loaded", () => {
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA", "BBBBBBBB"]));
    });

    it("no script given", () => {
      assert.isTrue(ScriptRegistry.isLoaded([]));
    });
  });

  describe("markFailed()", () => {
    it("marks the script failed", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "requested");

      ScriptRegistry.markFailed("AAAAAAAA");

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
      ]);
    });

    it("rejects the promises waiting for the script, with its digest, and leaves the others waiting", async () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "requested");
      ScriptRegistry.statuses.set("BBBBBBBB", "requested");

      const promise = ScriptRegistry.whenLoaded(["AAAAAAAA", "BBBBBBBB"]);
      ScriptRegistry.whenLoaded(["BBBBBBBB"]);

      ScriptRegistry.markFailed("AAAAAAAA");

      let rejectedWith = null;

      try {
        await promise;
      } catch (digest) {
        rejectedWith = digest;
      }

      assert.equal(rejectedWith, "AAAAAAAA");

      assert.deepStrictEqual(
        ScriptRegistry.waiters.map((waiter) => waiter.digests),
        [["BBBBBBBB"]],
      );
    });
  });

  describe("markFailedUnlessAnnounced()", () => {
    it("marks failed a script that ran without announcing itself, and rejects the promises waiting for it", async () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "requested");
      const promise = ScriptRegistry.whenLoaded(["AAAAAAAA"]);

      ScriptRegistry.markFailedUnlessAnnounced("AAAAAAAA");

      let rejectedWith = null;

      try {
        await promise;
      } catch (digest) {
        rejectedWith = digest;
      }

      assert.equal(rejectedWith, "AAAAAAAA");

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
      ]);
    });

    it("leaves a script that announced itself and is waiting to be defined as it is", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "requested");

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "AAAAAAAA"},
      ];

      ScriptRegistry.markFailedUnlessAnnounced("AAAAAAAA");

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
      ]);
    });

    it("leaves a loaded or failed script as it is", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "failed");

      ScriptRegistry.markFailedUnlessAnnounced("AAAAAAAA");
      ScriptRegistry.markFailedUnlessAnnounced("BBBBBBBB");

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
        ["BBBBBBBB", "failed"],
      ]);
    });
  });

  describe("markRequested()", () => {
    it("leaves a script that has a status as it is", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "failed");

      ScriptRegistry.markRequested(["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
        ["BBBBBBBB", "failed"],
      ]);
    });

    it("marks a script with no status requested", () => {
      ScriptRegistry.markRequested(["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
        ["BBBBBBBB", "requested"],
      ]);
    });
  });

  describe("request()", () => {
    const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
    const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

    it("appends a script element for each script with no status", () => {
      ScriptRegistry.request([scriptA, scriptB], () => null);

      const scripts = requestedScripts();

      assert.deepStrictEqual(
        scripts.map((script) => script.getAttribute("src")),
        ["/hologram/chunk-AAAAAAAA.js", "/hologram/chunk-BBBBBBBB.js"],
      );

      assert.isTrue(scripts.every((script) => script.async === true));
      assert.isTrue(scripts.every((script) => script.fetchPriority === "high"));
    });

    it("gives each script element the document's nonce", () => {
      App.cspNonce = "my_nonce";

      try {
        ScriptRegistry.request([scriptA, scriptB], () => null);
      } finally {
        App.cspNonce = null;
      }

      assert.isTrue(
        requestedScripts().every((script) => script.nonce === "my_nonce"),
      );
    });

    it("assigns each script's URL through the Trusted Types policy", () => {
      const assignedUrls = [];

      TrustedTypes.cachedPolicy = undefined;

      globalThis.trustedTypes = {
        createPolicy: (_name, rules) => ({
          createScriptURL: (url) => {
            assignedUrls.push(url);
            return rules.createScriptURL(url);
          },
        }),
      };

      try {
        ScriptRegistry.request([scriptA, scriptB], () => null);
      } finally {
        delete globalThis.trustedTypes;
        TrustedTypes.cachedPolicy = undefined;
      }

      assert.deepStrictEqual(assignedUrls, [
        "/hologram/chunk-AAAAAAAA.js",
        "/hologram/chunk-BBBBBBBB.js",
      ]);
    });

    it("gives the script elements no nonce when the document has none", () => {
      ScriptRegistry.request([scriptA], () => null);

      assert.equal(requestedScripts()[0].nonce, "");
    });

    it("fetches a script that failed again", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "failed");

      ScriptRegistry.request([scriptA], () => null);

      assert.deepStrictEqual(
        requestedScripts().map((script) => script.getAttribute("src")),
        ["/hologram/chunk-AAAAAAAA.js"],
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
      ]);
    });

    it("marks each script requested", () => {
      ScriptRegistry.request([scriptA, scriptB], () => null);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
        ["BBBBBBBB", "requested"],
      ]);
    });

    it("passes over a script that is loaded or requested", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "requested");

      ScriptRegistry.request([scriptA, scriptB], () => null);

      assert.deepStrictEqual(requestedScripts(), []);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
        ["BBBBBBBB", "requested"],
      ]);
    });

    it("a script that fails to load is marked failed, reported to the caller and raised", () => {
      const onFailure = sinon.spy();

      ScriptRegistry.request([scriptA, scriptB], onFailure);

      const [script] = requestedScripts();

      assert.throws(
        () => script.onerror(),
        HologramRuntimeError,
        "Failed to load script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
        ["BBBBBBBB", "requested"],
      ]);

      sinon.assert.calledOnceWithExactly(onFailure, "AAAAAAAA");
    });

    it("a script that runs without announcing itself is marked failed, reported to the caller and raised", () => {
      const onFailure = sinon.spy();

      ScriptRegistry.request([scriptA, scriptB], onFailure);

      const [script] = requestedScripts();

      assert.throws(
        () => script.onload(),
        HologramRuntimeError,
        "Failed to run script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
        ["BBBBBBBB", "requested"],
      ]);

      sinon.assert.calledOnceWithExactly(onFailure, "AAAAAAAA");
    });

    // As the script runs, while what its caller waits for still is, and not at its load event,
    // which comes after the promise callbacks the failure set off have run.
    it("a script whose definitions raise is reported to the caller as they raise, and raised after their own error", () => {
      const clock = sinon.useFakeTimers();
      const defineError = new Error("my define error");
      const onFailure = sinon.spy();

      try {
        ScriptRegistry.request([scriptA, scriptB], onFailure);

        globalThis.Hologram.pendingScripts = [
          {
            define: () => {
              throw defineError;
            },
            digest: "AAAAAAAA",
          },
        ];

        assert.throws(() => ScriptRegistry.defineLoaded(deps), defineError);

        sinon.assert.calledOnceWithExactly(onFailure, "AAAAAAAA");

        assert.throws(
          () => clock.runAll(),
          HologramRuntimeError,
          "Failed to define script: /hologram/chunk-AAAAAAAA.js",
        );

        assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
          ["AAAAAAAA", "failed"],
          ["BBBBBBBB", "requested"],
        ]);

        // The load event that follows reports nothing more.
        assert.doesNotThrow(() => requestedScripts()[0].onload());
        sinon.assert.calledOnce(onFailure);
      } finally {
        clock.restore();
      }
    });

    it("a script whose definitions raise is not raised when the caller says it was prepared for that", () => {
      const clock = sinon.useFakeTimers();
      const defineError = new Error("my define error");
      const onFailure = sinon.stub().returns(true);

      try {
        ScriptRegistry.request([scriptA], onFailure);

        globalThis.Hologram.pendingScripts = [
          {
            define: () => {
              throw defineError;
            },
            digest: "AAAAAAAA",
          },
        ];

        assert.throws(() => ScriptRegistry.defineLoaded(deps), defineError);

        sinon.assert.calledOnceWithExactly(onFailure, "AAAAAAAA");
        assert.equal(clock.countTimers(), 0);
      } finally {
        clock.restore();
      }
    });

    it("a script that failed is reported to the caller once", () => {
      const onFailure = sinon.stub().returns(true);

      ScriptRegistry.request([scriptA], onFailure);

      const [script] = requestedScripts();
      script.onerror();
      ScriptRegistry.markFailed("AAAAAAAA");

      sinon.assert.calledOnce(onFailure);
    });

    it("a script that loaded is not reported to the caller when it is marked failed later", () => {
      const onFailure = sinon.spy();

      ScriptRegistry.request([scriptA], onFailure);
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "AAAAAAAA"},
      ];
      ScriptRegistry.defineLoaded(deps);

      assert.doesNotThrow(() => ScriptRegistry.markFailed("AAAAAAAA"));
      sinon.assert.notCalled(onFailure);
    });

    // The runtime marks the document's own scripts failed from listeners of its own, which run
    // before the script element's (see Hologram.trackInitialScripts).
    it("a script that ran without announcing itself is reported to the caller with that reason when it was marked failed before its load event", () => {
      const onFailure = sinon.spy();

      ScriptRegistry.request([scriptA], onFailure);

      assert.throws(
        () => ScriptRegistry.markFailedUnlessAnnounced("AAAAAAAA"),
        HologramRuntimeError,
        "Failed to run script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.doesNotThrow(() => requestedScripts()[0].onload());
      sinon.assert.calledOnceWithExactly(onFailure, "AAAAAAAA");
    });

    it("a script that runs and is loaded by then is left as it is", () => {
      const onFailure = sinon.spy();

      ScriptRegistry.request([scriptA], onFailure);
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      const [script] = requestedScripts();

      assert.doesNotThrow(() => script.onload());

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
      ]);

      sinon.assert.notCalled(onFailure);
    });

    it("a script that fails to load is not raised when the caller says it was prepared for that", () => {
      const onFailure = sinon.stub().returns(true);

      ScriptRegistry.request([scriptA], onFailure);

      const [script] = requestedScripts();

      assert.doesNotThrow(() => script.onerror());

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
      ]);

      sinon.assert.calledOnceWithExactly(onFailure, "AAAAAAAA");
    });
  });

  describe("whenLoaded()", () => {
    const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
    const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

    // Lets the continuations of the promises settled so far run.
    const flushPromises = () =>
      new Promise((resolve) => setTimeout(resolve, 0));

    const announce = (digest) => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: digest},
      ];
      ScriptRegistry.defineLoaded(deps);
    };

    it("forgets a promise once it is settled", async () => {
      ScriptRegistry.request([scriptA, scriptB], () => null);

      const promise = ScriptRegistry.whenLoaded(["AAAAAAAA"]);
      const otherPromise = ScriptRegistry.whenLoaded(["BBBBBBBB"]);

      announce("AAAAAAAA");
      await promise;

      assert.deepStrictEqual(
        ScriptRegistry.waiters.map((waiter) => waiter.digests),
        [["BBBBBBBB"]],
      );

      announce("BBBBBBBB");
      await otherPromise;

      assert.deepStrictEqual(ScriptRegistry.waiters, []);
    });

    it("is resolved already for no script", async () => {
      await ScriptRegistry.whenLoaded([]);

      assert.deepStrictEqual(ScriptRegistry.waiters, []);
    });

    it("is resolved already for scripts that are loaded", async () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "loaded");

      await ScriptRegistry.whenLoaded(["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(ScriptRegistry.waiters, []);
    });

    it("resolves when the last of the scripts is loaded, and not before", async () => {
      const onResolved = sinon.spy();

      ScriptRegistry.request([scriptA, scriptB], () => null);
      ScriptRegistry.whenLoaded(["AAAAAAAA", "BBBBBBBB"]).then(onResolved);

      announce("AAAAAAAA");
      await flushPromises();

      sinon.assert.notCalled(onResolved);

      announce("BBBBBBBB");
      await flushPromises();

      sinon.assert.calledOnce(onResolved);
    });

    it("is rejected already, with the digest, for a script that has failed", async () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "failed");

      let rejectedWith = null;

      try {
        await ScriptRegistry.whenLoaded(["AAAAAAAA", "BBBBBBBB"]);
      } catch (digest) {
        rejectedWith = digest;
      }

      assert.equal(rejectedWith, "BBBBBBBB");
      assert.deepStrictEqual(ScriptRegistry.waiters, []);
    });

    it("rejects with the digest when one of the scripts fails to load", async () => {
      const onRejected = sinon.spy();
      const onOtherResolved = sinon.spy();

      ScriptRegistry.request([scriptA, scriptB], () => null);
      ScriptRegistry.whenLoaded(["AAAAAAAA", "BBBBBBBB"]).catch(onRejected);
      ScriptRegistry.whenLoaded(["AAAAAAAA"]).then(onOtherResolved);

      const failedScript = requestedScripts().find(
        (script) => script.getAttribute("src") === scriptB.path,
      );

      assert.throws(() => failedScript.onerror(), HologramRuntimeError);
      await flushPromises();

      sinon.assert.calledOnceWithExactly(onRejected, "BBBBBBBB");
      sinon.assert.notCalled(onOtherResolved);

      assert.deepStrictEqual(
        ScriptRegistry.waiters.map((waiter) => waiter.digests),
        [["AAAAAAAA"]],
      );
    });
  });
});
