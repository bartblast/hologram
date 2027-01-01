"use strict";

import {
  assert,
  assertRaisedLater,
  defineRuntimeGlobals,
  errorsRaisedLater,
  sinon,
} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import TrustedTypes from "../../assets/js/trusted_types.mjs";

defineRuntimeGlobals();

describe("ScriptRegistry", () => {
  const deps = {dep: "dep"};

  const requestedScripts = () =>
    Array.from(document.head.querySelectorAll("script[src^='/hologram/']"));

  // Has the script with the given digest run, and its functions defined with the given function.
  const arrive = (digest, define = () => null) => {
    globalThis.Hologram.pendingScripts = [{define: define, digest: digest}];

    return ScriptRegistry.defineLoaded(deps);
  };

  beforeEach(() => {
    ScriptRegistry.defineFunctions.clear();
    ScriptRegistry.failureHandler = null;
    ScriptRegistry.loadHandler = null;
    ScriptRegistry.neededDigests.clear();
    ScriptRegistry.outdatedDigests.clear();
    ScriptRegistry.paths.clear();
    ScriptRegistry.reportedLoads.clear();
    ScriptRegistry.unsettledRequests.clear();
    ScriptRegistry.sharedPageCodeDigests.clear();
    ScriptRegistry.statuses.clear();
    ScriptRegistry.waiters = [];
    delete globalThis.Hologram.pendingScripts;
  });

  afterEach(() => {
    ScriptRegistry.defineFunctions.clear();
    ScriptRegistry.failureHandler = null;
    ScriptRegistry.loadHandler = null;
    ScriptRegistry.neededDigests.clear();
    ScriptRegistry.outdatedDigests.clear();
    ScriptRegistry.paths.clear();
    ScriptRegistry.reportedLoads.clear();
    ScriptRegistry.unsettledRequests.clear();
    ScriptRegistry.sharedPageCodeDigests.clear();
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

    it("names each script as the one being defined while its define runs, and none after", () => {
      const digests = [];

      globalThis.Hologram.pendingScripts = [
        {
          define: () => digests.push(Interpreter.definingScriptDigest),
          digest: "AAAAAAAA",
        },
        {
          define: () => {
            digests.push(Interpreter.definingScriptDigest);
            throw new Error("define failed");
          },
          digest: "BBBBBBBB",
        },
      ];

      assert.throws(() => ScriptRegistry.defineLoaded(deps), "define failed");

      assert.deepStrictEqual(digests, ["AAAAAAAA", "BBBBBBBB"]);
      assert.isNull(Interpreter.definingScriptDigest);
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

    // Another tool added a second copy of the script's element, and the second run raised.
    it("keeps a loaded script loaded when another run of it raises, and raises the error", () => {
      const error = new Error("my error");
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      globalThis.Hologram.pendingScripts = [
        {
          define: () => {
            throw error;
          },
          digest: "AAAAAAAA",
        },
      ];

      assert.throws(() => ScriptRegistry.defineLoaded(deps), error);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
      ]);

      sinon.assert.notCalled(failureHandler);
    });

    it("keeps a script loaded when one run of it defines its functions and another run of it raises", () => {
      const error = new Error("my error");

      globalThis.Hologram.pendingScripts = [
        {
          define: () => {
            throw error;
          },
          digest: "AAAAAAAA",
        },
        {define: () => null, digest: "AAAAAAAA"},
      ];

      assert.throws(() => ScriptRegistry.defineLoaded(deps), error);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
      ]);
    });

    it("keeps the define function of each script, but not of one whose definitions raise", () => {
      const define = () => null;

      arrive("AAAAAAAA", define);

      assert.throws(
        () =>
          arrive("BBBBBBBB", () => {
            throw new Error("my error");
          }),
        "my error",
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.defineFunctions), [
        ["AAAAAAAA", define],
      ]);
    });

    it("keeps the define function of a loaded script when another run of it raises", () => {
      arrive("AAAAAAAA");

      assert.throws(
        () =>
          arrive("AAAAAAAA", () => {
            throw new Error("my error");
          }),
        "my error",
      );

      assert.isTrue(ScriptRegistry.defineFunctions.has("AAAAAAAA"));
    });

    describe("with an outdated script", () => {
      const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
      const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

      let define, failureHandler, loadHandler;

      beforeEach(() => {
        define = sinon.spy();
        failureHandler = sinon.spy();
        loadHandler = sinon.spy();
        ScriptRegistry.failureHandler = failureHandler;
        ScriptRegistry.loadHandler = loadHandler;
      });

      it("keeps its define function instead of calling it, reports nothing and leaves it out of the returned digests", () => {
        ScriptRegistry.markRequested([scriptA]);
        ScriptRegistry.outdateScripts();

        globalThis.Hologram.pendingScripts = [
          {define: define, digest: "AAAAAAAA", isSharedPageCode: true},
          {define: () => null, digest: "BBBBBBBB"},
        ];

        assert.deepStrictEqual(ScriptRegistry.defineLoaded(deps), ["BBBBBBBB"]);

        sinon.assert.notCalled(define);
        sinon.assert.notCalled(failureHandler);
        sinon.assert.notCalled(loadHandler);

        assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
          ["AAAAAAAA", "kept"],
          ["BBBBBBBB", "loaded"],
        ]);

        assert.equal(ScriptRegistry.defineFunctions.get("AAAAAAAA"), define);
        assert.isTrue(ScriptRegistry.isSharedPageCode("AAAAAAAA"));
        assert.isFalse(ScriptRegistry.unsettledRequests.has("AAAAAAAA"));
      });

      it("leaves a loaded one loaded when a second copy of it runs, without defining it", () => {
        arrive("AAAAAAAA");
        ScriptRegistry.outdateScripts();

        assert.deepStrictEqual(arrive("AAAAAAAA", define), []);

        sinon.assert.notCalled(define);
        assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      });

      it("defines one that a promise waits for, and leaves it outdated", async () => {
        ScriptRegistry.markRequested([scriptA]);
        const promise = ScriptRegistry.whenLoaded(["AAAAAAAA"]);
        ScriptRegistry.outdateScripts();

        assert.deepStrictEqual(arrive("AAAAAAAA", define), ["AAAAAAAA"]);
        await promise;

        sinon.assert.calledOnceWithExactly(define, deps);
        sinon.assert.calledOnceWithExactly(loadHandler, scriptA);
        assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
        assert.isTrue(ScriptRegistry.outdatedDigests.has("AAAAAAAA"));
      });

      it("defines one that was requested since it became outdated, and leaves it outdated", () => {
        ScriptRegistry.markRequested([scriptA]);
        ScriptRegistry.outdateScripts();
        ScriptRegistry.request([scriptA]);

        arrive("AAAAAAAA", define);

        sinon.assert.calledOnceWithExactly(define, deps);
        assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
        assert.isTrue(ScriptRegistry.outdatedDigests.has("AAAAAAAA"));
        assert.deepStrictEqual(requestedScripts(), []);
      });

      it("defines one that failed and was fetched again since it became outdated", () => {
        ScriptRegistry.statuses.set("AAAAAAAA", "failed");
        ScriptRegistry.outdateScripts();
        ScriptRegistry.request([scriptA]);

        arrive("AAAAAAAA", define);

        assert.lengthOf(requestedScripts(), 1);
        sinon.assert.calledOnceWithExactly(define, deps);
      });

      it("keeps one that loaded for a request, was marked failed later and runs once more", () => {
        ScriptRegistry.request([scriptA]);
        ScriptRegistry.outdateScripts();
        ScriptRegistry.request([scriptA]);

        // A copy of the script's element from another tool runs before the registry's own element fails.
        arrive("AAAAAAAA");
        requestedScripts()[0].onerror();
        assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA"]));

        assert.deepStrictEqual(arrive("AAAAAAAA", define), []);

        sinon.assert.notCalled(define);
        assert.isTrue(ScriptRegistry.isKept("AAAAAAAA"));
      });

      it("defines a script nobody requested, which the tab never heard of", () => {
        ScriptRegistry.markRequested([scriptB]);
        ScriptRegistry.outdateScripts();

        arrive("AAAAAAAA", define);

        sinon.assert.calledOnceWithExactly(define, deps);
        assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      });
    });

    describe("with a load handler", () => {
      const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
      const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

      const failingDefine = () => {
        throw new Error("my error");
      };

      let loadHandler;

      beforeEach(() => {
        loadHandler = sinon.spy();
        ScriptRegistry.loadHandler = loadHandler;
      });

      it("reports each requested script to it, in the order the scripts ran", () => {
        ScriptRegistry.markRequested([scriptA, scriptB]);

        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: "BBBBBBBB"},
          {define: () => null, digest: "AAAAAAAA"},
        ];

        ScriptRegistry.defineLoaded(deps);

        assert.deepStrictEqual(loadHandler.args, [[scriptB], [scriptA]]);
      });

      it("reports a script once it's defined and marked loaded, before the promises waiting for it resolve", () => {
        const define = sinon.spy();
        let statusWhenReported = null;
        let waiterCountWhenReported = null;

        ScriptRegistry.loadHandler = () => {
          sinon.assert.calledOnce(define);
          statusWhenReported = ScriptRegistry.statuses.get("AAAAAAAA");
          waiterCountWhenReported = ScriptRegistry.waiters.length;
        };

        ScriptRegistry.markRequested([scriptA]);
        ScriptRegistry.whenLoaded(["AAAAAAAA"]);

        globalThis.Hologram.pendingScripts = [
          {define: define, digest: "AAAAAAAA"},
        ];

        ScriptRegistry.defineLoaded(deps);

        assert.equal(statusWhenReported, "loaded");
        assert.equal(waiterCountWhenReported, 1);
        assert.deepStrictEqual(ScriptRegistry.waiters, []);
      });

      it("doesn't report a script without a path", () => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: "AAAAAAAA"},
        ];

        ScriptRegistry.defineLoaded(deps);

        sinon.assert.notCalled(loadHandler);
      });

      it("doesn't report a second run of a script", () => {
        ScriptRegistry.markRequested([scriptA]);

        for (let run = 0; run < 2; ++run) {
          globalThis.Hologram.pendingScripts = [
            {define: () => null, digest: "AAAAAAAA"},
          ];

          ScriptRegistry.defineLoaded(deps);
        }

        sinon.assert.calledOnceWithExactly(loadHandler, scriptA);
      });

      it("doesn't report a script whose definitions raise, and reports the ones after it", () => {
        ScriptRegistry.failureHandler = () => true;
        ScriptRegistry.markRequested([scriptA, scriptB]);

        globalThis.Hologram.pendingScripts = [
          {define: failingDefine, digest: "AAAAAAAA"},
          {define: () => null, digest: "BBBBBBBB"},
        ];

        assert.throws(() => ScriptRegistry.defineLoaded(deps), "my error");

        sinon.assert.calledOnceWithExactly(loadHandler, scriptB);
      });

      // Another tool added a copy of the script's element, and that one works.
      describe("and a copy of the script's element from another tool", () => {
        const runCopy = () => {
          globalThis.Hologram.pendingScripts = [
            {define: () => null, digest: "AAAAAAAA"},
          ];

          ScriptRegistry.defineLoaded(deps);
        };

        beforeEach(() => {
          ScriptRegistry.failureHandler = () => true;
        });

        it("reports a script that couldn't be fetched, once the copy defines it", () => {
          ScriptRegistry.request([scriptA]);
          requestedScripts()[0].onerror();

          sinon.assert.notCalled(loadHandler);

          runCopy();

          sinon.assert.calledOnceWithExactly(loadHandler, scriptA);
        });

        it("reports a script whose definitions raised, once the copy defines it", () => {
          ScriptRegistry.request([scriptA]);

          globalThis.Hologram.pendingScripts = [
            {define: failingDefine, digest: "AAAAAAAA"},
          ];

          assert.throws(() => ScriptRegistry.defineLoaded(deps), "my error");
          sinon.assert.notCalled(loadHandler);

          runCopy();

          sinon.assert.calledOnceWithExactly(loadHandler, scriptA);
        });

        it("doesn't report a script again that the copy defined, that was marked failed and that loads when it's requested again", () => {
          ScriptRegistry.request([scriptA]);
          runCopy();
          requestedScripts()[0].onerror();

          assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA"]));

          ScriptRegistry.request([scriptA]);
          runCopy();

          assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
          sinon.assert.calledOnceWithExactly(loadHandler, scriptA);
        });
      });
    });
  });

  describe("hasFailed()", () => {
    beforeEach(() => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "requested");
      ScriptRegistry.statuses.set("CCCCCCCC", "failed");
      ScriptRegistry.statuses.set("EEEEEEEE", "kept");
    });

    it("a failed script among the given ones", () => {
      assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA", "CCCCCCCC"]));
    });

    it("no failed script among the given ones", () => {
      assert.isFalse(
        ScriptRegistry.hasFailed(["AAAAAAAA", "BBBBBBBB", "DDDDDDDD"]),
      );
    });

    it("a kept script given", () => {
      assert.isFalse(ScriptRegistry.hasFailed(["EEEEEEEE"]));
    });

    it("no script given", () => {
      assert.isFalse(ScriptRegistry.hasFailed([]));
    });
  });

  it("isKept()", () => {
    ScriptRegistry.statuses.set("AAAAAAAA", "kept");
    ScriptRegistry.statuses.set("BBBBBBBB", "loaded");

    assert.isTrue(ScriptRegistry.isKept("AAAAAAAA"));
    assert.isFalse(ScriptRegistry.isKept("BBBBBBBB"));
    assert.isFalse(ScriptRegistry.isKept("CCCCCCCC"));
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

    it("a kept script among the given ones", () => {
      ScriptRegistry.statuses.set("EEEEEEEE", "kept");

      assert.isFalse(ScriptRegistry.isLoaded(["AAAAAAAA", "EEEEEEEE"]));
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

  it("isOutdated()", () => {
    arrive("AAAAAAAA");
    ScriptRegistry.outdateScripts();
    arrive("BBBBBBBB");

    assert.isTrue(ScriptRegistry.isOutdated("AAAAAAAA"));
    assert.isFalse(ScriptRegistry.isOutdated("BBBBBBBB"));
    assert.isFalse(ScriptRegistry.isOutdated("CCCCCCCC"));
  });

  it("isSharedPageCode()", () => {
    globalThis.Hologram.pendingScripts = [
      {define: () => null, digest: "AAAAAAAA", isSharedPageCode: true},
      {define: () => null, digest: "BBBBBBBB"},
    ];

    assert.isFalse(ScriptRegistry.isSharedPageCode("AAAAAAAA"));

    ScriptRegistry.defineLoaded(deps);

    assert.isTrue(ScriptRegistry.isSharedPageCode("AAAAAAAA"));
    assert.isFalse(ScriptRegistry.isSharedPageCode("BBBBBBBB"));
    assert.isFalse(ScriptRegistry.isSharedPageCode("CCCCCCCC"));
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

    it("leaves a loaded, failed or kept script as it is", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "failed");
      ScriptRegistry.statuses.set("CCCCCCCC", "kept");

      ScriptRegistry.markFailedUnlessAnnounced("AAAAAAAA");
      ScriptRegistry.markFailedUnlessAnnounced("BBBBBBBB");
      ScriptRegistry.markFailedUnlessAnnounced("CCCCCCCC");

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
        ["BBBBBBBB", "failed"],
        ["CCCCCCCC", "kept"],
      ]);
    });
  });

  describe("markRequested()", () => {
    const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
    const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

    it("leaves a script that has a status as it is", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "failed");

      ScriptRegistry.markRequested([scriptA, scriptB]);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
        ["BBBBBBBB", "failed"],
      ]);

      assert.deepStrictEqual(Array.from(ScriptRegistry.paths), []);
    });

    it("marks a script with no status requested", () => {
      ScriptRegistry.markRequested([scriptA, scriptB]);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
        ["BBBBBBBB", "requested"],
      ]);
    });

    // The document's own scripts, which fail like the ones requested since.
    it("a script it marks requested that fails is reported to the failure handler and raised with its path", () => {
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.markRequested([scriptA, scriptB]);

      assertRaisedLater(
        () => ScriptRegistry.markFailed("BBBBBBBB"),
        HologramRuntimeError,
        "Failed to load script: /hologram/chunk-BBBBBBBB.js",
      );

      sinon.assert.calledOnceWithExactly(failureHandler, "BBBBBBBB");
    });
  });

  describe("outdateScripts()", () => {
    const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
    const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

    it("outdates every script that has a status, and returns the ones that weren't outdated yet", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "requested");
      ScriptRegistry.statuses.set("CCCCCCCC", "failed");

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: [],
        outdated: ["AAAAAAAA", "BBBBBBBB", "CCCCCCCC"],
      });

      ScriptRegistry.statuses.set("DDDDDDDD", "loaded");

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: [],
        outdated: ["DDDDDDDD"],
      });

      assert.deepStrictEqual(
        Array.from(ScriptRegistry.outdatedDigests.keys()),
        ["AAAAAAAA", "BBBBBBBB", "CCCCCCCC", "DDDDDDDD"],
      );
    });

    it("forgets a loaded script at the third move, once, and leaves it loaded and outdated", () => {
      ScriptRegistry.markRequested([scriptA]);
      arrive("AAAAAAAA");

      ScriptRegistry.outdateScripts();
      ScriptRegistry.outdateScripts();
      assert.isTrue(ScriptRegistry.defineFunctions.has("AAAAAAAA"));

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: ["AAAAAAAA"],
        outdated: [],
      });

      assert.isFalse(ScriptRegistry.defineFunctions.has("AAAAAAAA"));
      assert.isFalse(ScriptRegistry.reportedLoads.has("AAAAAAAA"));
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.isTrue(ScriptRegistry.outdatedDigests.has("AAAAAAAA"));

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: [],
        outdated: [],
      });
    });

    it("forgets a kept script at the third move, as if the tab never heard of it", () => {
      ScriptRegistry.markRequested([scriptA]);
      ScriptRegistry.outdateScripts();
      arrive("AAAAAAAA");

      ScriptRegistry.outdateScripts();
      assert.isTrue(ScriptRegistry.isKept("AAAAAAAA"));

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: ["AAAAAAAA"],
        outdated: [],
      });

      assert.isFalse(ScriptRegistry.defineFunctions.has("AAAAAAAA"));
      assert.isFalse(ScriptRegistry.outdatedDigests.has("AAAAAAAA"));
      assert.isFalse(ScriptRegistry.statuses.has("AAAAAAAA"));

      ScriptRegistry.request([scriptA]);
      assert.lengthOf(requestedScripts(), 1);
    });

    it("leaves a script still on its way at the third move as it is", () => {
      ScriptRegistry.markRequested([scriptA]);

      ScriptRegistry.outdateScripts();
      ScriptRegistry.outdateScripts();

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: [],
        outdated: [],
      });

      arrive("AAAAAAAA");
      assert.isTrue(ScriptRegistry.isKept("AAAAAAAA"));
    });

    it("doesn't forget a script that a payload named in between", () => {
      arrive("AAAAAAAA");
      arrive("BBBBBBBB");

      ScriptRegistry.outdateScripts();
      ScriptRegistry.renew([scriptB]);
      ScriptRegistry.defineLoaded(deps);

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: [],
        outdated: ["BBBBBBBB"],
      });

      assert.deepStrictEqual(ScriptRegistry.outdateScripts(), {
        forgotten: ["AAAAAAAA"],
        outdated: [],
      });

      assert.isTrue(ScriptRegistry.defineFunctions.has("BBBBBBBB"));
    });
  });

  describe("renew()", () => {
    const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
    const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

    it("has a loaded script's kept function run again, with no script element", () => {
      const define = sinon.spy();
      arrive("AAAAAAAA", define);
      ScriptRegistry.outdateScripts();

      assert.deepStrictEqual(ScriptRegistry.renew([scriptA]), ["AAAAAAAA"]);
      assert.deepStrictEqual(ScriptRegistry.defineLoaded(deps), ["AAAAAAAA"]);

      sinon.assert.calledTwice(define);
      sinon.assert.alwaysCalledWithExactly(define, deps);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.isFalse(ScriptRegistry.outdatedDigests.has("AAAAAAAA"));
      assert.deepStrictEqual(requestedScripts(), []);
    });

    it("has a kept script's function run and its load reported, with no script element", () => {
      const define = sinon.spy();
      const loadHandler = sinon.spy();
      ScriptRegistry.loadHandler = loadHandler;
      ScriptRegistry.markRequested([scriptA]);
      ScriptRegistry.outdateScripts();
      arrive("AAAAAAAA", define);

      assert.deepStrictEqual(ScriptRegistry.renew([scriptA]), ["AAAAAAAA"]);
      ScriptRegistry.defineLoaded(deps);

      sinon.assert.calledOnceWithExactly(define, deps);
      sinon.assert.calledOnceWithExactly(loadHandler, scriptA);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.deepStrictEqual(requestedScripts(), []);
    });

    it("puts the scripts back in the order given, after the ones that ran, and keeps what they said of themselves", () => {
      const define = () => null;

      globalThis.Hologram.pendingScripts = [
        {define: define, digest: "AAAAAAAA", isSharedPageCode: true},
        {define: define, digest: "BBBBBBBB"},
      ];

      ScriptRegistry.defineLoaded(deps);
      ScriptRegistry.outdateScripts();

      const ranScript = {define: define, digest: "CCCCCCCC"};
      globalThis.Hologram.pendingScripts = [ranScript];

      ScriptRegistry.renew([scriptB, scriptA]);

      assert.deepStrictEqual(globalThis.Hologram.pendingScripts, [
        ranScript,
        {define: define, digest: "BBBBBBBB", isSharedPageCode: false},
        {define: define, digest: "AAAAAAAA", isSharedPageCode: true},
      ]);
    });

    it("has a script still on its way defined when it arrives", () => {
      const define = sinon.spy();
      ScriptRegistry.markRequested([scriptA]);
      ScriptRegistry.outdateScripts();

      assert.deepStrictEqual(ScriptRegistry.renew([scriptA]), []);
      ScriptRegistry.request([scriptA]);
      assert.deepStrictEqual(requestedScripts(), []);

      arrive("AAAAAAAA", define);

      sinon.assert.calledOnceWithExactly(define, deps);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
    });

    it("leaves a failed script to be fetched again", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "failed");
      ScriptRegistry.outdateScripts();

      assert.deepStrictEqual(ScriptRegistry.renew([scriptA]), []);
      assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA"]));

      ScriptRegistry.request([scriptA]);
      assert.lengthOf(requestedScripts(), 1);
    });

    it("leaves a loaded script that was forgotten to be fetched again, and its load to be reported again", () => {
      const loadHandler = sinon.spy();
      ScriptRegistry.loadHandler = loadHandler;
      ScriptRegistry.markRequested([scriptA]);
      arrive("AAAAAAAA");

      for (let move = 0; move < 3; ++move) {
        ScriptRegistry.outdateScripts();
      }

      assert.deepStrictEqual(ScriptRegistry.renew([scriptA]), []);
      assert.isFalse(ScriptRegistry.statuses.has("AAAAAAAA"));

      ScriptRegistry.request([scriptA]);
      assert.lengthOf(requestedScripts(), 1);

      arrive("AAAAAAAA");
      assert.deepStrictEqual(loadHandler.args, [[scriptA], [scriptA]]);
    });

    it("leaves a script that isn't outdated, or that the tab never heard of, as it is", () => {
      arrive("AAAAAAAA");

      assert.deepStrictEqual(ScriptRegistry.renew([scriptA, scriptB]), []);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
      ]);

      assert.deepStrictEqual(globalThis.Hologram.pendingScripts, []);
    });

    it("has the script's load reported again, once", () => {
      const loadHandler = sinon.spy();
      ScriptRegistry.loadHandler = loadHandler;
      ScriptRegistry.markRequested([scriptA]);
      arrive("AAAAAAAA");
      ScriptRegistry.outdateScripts();

      ScriptRegistry.renew([scriptA]);
      ScriptRegistry.defineLoaded(deps);
      arrive("AAAAAAAA");

      assert.deepStrictEqual(loadHandler.args, [[scriptA], [scriptA]]);
    });

    it("has a script whose definitions raise this time marked failed and reported, and its define function dropped", () => {
      const defineError = new Error("my error");
      const define = sinon.stub();
      const failureHandler = sinon.spy();
      define.onSecondCall().throws(defineError);
      ScriptRegistry.failureHandler = failureHandler;

      arrive("AAAAAAAA", define);
      ScriptRegistry.outdateScripts();
      ScriptRegistry.renew([scriptA]);

      assertRaisedLater(
        () =>
          assert.throws(() => ScriptRegistry.defineLoaded(deps), defineError),
        HologramRuntimeError,
        "Failed to define script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA"]));
      assert.isFalse(ScriptRegistry.defineFunctions.has("AAAAAAAA"));
      sinon.assert.calledOnceWithExactly(failureHandler, "AAAAAAAA");
    });

    it("has a script that becomes outdated again on its way kept, also when it was requested while it was outdated before", () => {
      const define = sinon.spy();
      ScriptRegistry.markRequested([scriptA]);
      ScriptRegistry.outdateScripts();
      ScriptRegistry.request([scriptA]);
      ScriptRegistry.renew([scriptA]);
      ScriptRegistry.outdateScripts();

      arrive("AAAAAAAA", define);

      sinon.assert.notCalled(define);
      assert.isTrue(ScriptRegistry.isKept("AAAAAAAA"));
    });
  });

  describe("request()", () => {
    const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
    const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

    it("appends a script element for each script with no status", () => {
      ScriptRegistry.request([scriptA, scriptB]);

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
        ScriptRegistry.request([scriptA, scriptB]);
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
        ScriptRegistry.request([scriptA, scriptB]);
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
      ScriptRegistry.request([scriptA]);

      assert.equal(requestedScripts()[0].nonce, "");
    });

    it("fetches a script that failed again", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "failed");

      ScriptRegistry.request([scriptA]);

      assert.deepStrictEqual(
        requestedScripts().map((script) => script.getAttribute("src")),
        ["/hologram/chunk-AAAAAAAA.js"],
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
      ]);
    });

    it("puts a kept script back to be defined, with no script element, and leaves it outdated", () => {
      const define = sinon.spy();
      const loadHandler = sinon.spy();
      ScriptRegistry.loadHandler = loadHandler;
      ScriptRegistry.markRequested([scriptA]);
      ScriptRegistry.outdateScripts();
      arrive("AAAAAAAA", define);

      assert.isTrue(ScriptRegistry.request([scriptA]));
      assert.deepStrictEqual(ScriptRegistry.defineLoaded(deps), ["AAAAAAAA"]);

      sinon.assert.calledOnceWithExactly(define, deps);
      sinon.assert.calledOnceWithExactly(loadHandler, scriptA);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.isTrue(ScriptRegistry.outdatedDigests.has("AAAAAAAA"));
      assert.deepStrictEqual(requestedScripts(), []);

      // A payload that names it later still has it run again.
      assert.deepStrictEqual(ScriptRegistry.renew([scriptA]), ["AAAAAAAA"]);
    });

    it("doesn't run an outdated loaded script again", () => {
      arrive("AAAAAAAA");
      ScriptRegistry.outdateScripts();

      assert.isFalse(ScriptRegistry.request([scriptA]));
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.deepStrictEqual(globalThis.Hologram.pendingScripts, []);
      assert.deepStrictEqual(requestedScripts(), []);
    });

    it("answers that no script was put back when it fetches them", () => {
      assert.isFalse(ScriptRegistry.request([scriptA, scriptB]));
    });

    it("marks each script requested", () => {
      ScriptRegistry.request([scriptA, scriptB]);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
        ["BBBBBBBB", "requested"],
      ]);
    });

    it("passes over a script that is loaded or requested", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "requested");

      ScriptRegistry.request([scriptA, scriptB]);

      assert.deepStrictEqual(requestedScripts(), []);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
        ["BBBBBBBB", "requested"],
      ]);
    });

    it("a script that fails to load is marked failed, reported to the failure handler and raised", () => {
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA, scriptB]);

      const [script] = requestedScripts();

      assertRaisedLater(
        () => script.onerror(),
        HologramRuntimeError,
        "Failed to load script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
        ["BBBBBBBB", "requested"],
      ]);

      sinon.assert.calledOnceWithExactly(failureHandler, "AAAAAAAA");
    });

    it("a script that runs without announcing itself is marked failed, reported to the failure handler and raised", () => {
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA, scriptB]);

      const [script] = requestedScripts();

      assertRaisedLater(
        () => script.onload(),
        HologramRuntimeError,
        "Failed to run script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
        ["BBBBBBBB", "requested"],
      ]);

      sinon.assert.calledOnceWithExactly(failureHandler, "AAAAAAAA");
    });

    // As the script runs, while what waits for it still does, and not at its load event, which
    // comes after the promise callbacks the failure set off have run.
    it("a script whose definitions raise is reported to the failure handler as they raise, and raised after their own error", () => {
      const defineError = new Error("my define error");
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA, scriptB]);

      globalThis.Hologram.pendingScripts = [
        {
          define: () => {
            throw defineError;
          },
          digest: "AAAAAAAA",
        },
      ];

      assertRaisedLater(
        () => {
          assert.throws(() => ScriptRegistry.defineLoaded(deps), defineError);
          sinon.assert.calledOnceWithExactly(failureHandler, "AAAAAAAA");
        },
        HologramRuntimeError,
        "Failed to define script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
        ["BBBBBBBB", "requested"],
      ]);

      // The load event that follows reports nothing more.
      const errors = errorsRaisedLater(() => requestedScripts()[0].onload());

      assert.deepStrictEqual(errors, []);
      sinon.assert.calledOnce(failureHandler);
    });

    it("a script whose definitions raise is not raised when the failure handler says the runtime was prepared for that", () => {
      const defineError = new Error("my define error");
      const failureHandler = sinon.stub().returns(true);
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA]);

      globalThis.Hologram.pendingScripts = [
        {
          define: () => {
            throw defineError;
          },
          digest: "AAAAAAAA",
        },
      ];

      const errors = errorsRaisedLater(() =>
        assert.throws(() => ScriptRegistry.defineLoaded(deps), defineError),
      );

      assert.deepStrictEqual(errors, []);
      sinon.assert.calledOnceWithExactly(failureHandler, "AAAAAAAA");
    });

    it("a script that failed is reported to the failure handler once", () => {
      const failureHandler = sinon.stub().returns(true);
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA]);

      const [script] = requestedScripts();
      script.onerror();
      ScriptRegistry.markFailed("AAAAAAAA");

      sinon.assert.calledOnce(failureHandler);
    });

    // A new need for a script is a new attempt, whose failure is news again.
    it("a script that fails, is requested again and fails again is reported and raised twice", () => {
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA]);

      assertRaisedLater(
        () => requestedScripts()[0].onerror(),
        HologramRuntimeError,
        "Failed to load script: /hologram/chunk-AAAAAAAA.js",
      );

      ScriptRegistry.request([scriptA]);

      assertRaisedLater(
        () => requestedScripts()[1].onerror(),
        HologramRuntimeError,
        "Failed to load script: /hologram/chunk-AAAAAAAA.js",
      );

      sinon.assert.calledTwice(failureHandler);
    });

    it("a script that loaded is not reported to the failure handler when it is marked failed later", () => {
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA]);
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "AAAAAAAA"},
      ];
      ScriptRegistry.defineLoaded(deps);

      const errors = errorsRaisedLater(() =>
        ScriptRegistry.markFailed("AAAAAAAA"),
      );

      assert.deepStrictEqual(errors, []);
      sinon.assert.notCalled(failureHandler);
    });

    // The runtime marks the document's own scripts failed from listeners of its own, which run
    // before the script element's (see InitialScripts.track).
    it("a script that ran without announcing itself is reported to the failure handler with that reason when it was marked failed before its load event", () => {
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA]);

      assertRaisedLater(
        () => ScriptRegistry.markFailedUnlessAnnounced("AAAAAAAA"),
        HologramRuntimeError,
        "Failed to run script: /hologram/chunk-AAAAAAAA.js",
      );

      const errors = errorsRaisedLater(() => requestedScripts()[0].onload());

      assert.deepStrictEqual(errors, []);
      sinon.assert.calledOnceWithExactly(failureHandler, "AAAAAAAA");
    });

    it("a script that runs and is loaded by then is left as it is", () => {
      const failureHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA]);
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      const [script] = requestedScripts();

      const errors = errorsRaisedLater(() => script.onload());

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "loaded"],
      ]);

      sinon.assert.notCalled(failureHandler);
    });

    it("a script that fails to load is not raised when the failure handler says the runtime was prepared for that", () => {
      const failureHandler = sinon.stub().returns(true);
      ScriptRegistry.failureHandler = failureHandler;

      ScriptRegistry.request([scriptA]);

      const [script] = requestedScripts();

      const errors = errorsRaisedLater(() => script.onerror());

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "failed"],
      ]);

      sinon.assert.calledOnceWithExactly(failureHandler, "AAAAAAAA");
    });
  });

  // What a web worker calls, with no request or path.
  describe("runAgain()", () => {
    it("puts the script back to be defined, marked requested, and reports nothing", () => {
      const define = sinon.spy();
      const failureHandler = sinon.spy();
      const loadHandler = sinon.spy();
      ScriptRegistry.failureHandler = failureHandler;
      ScriptRegistry.loadHandler = loadHandler;
      arrive("AAAAAAAA", define);

      assert.isTrue(ScriptRegistry.runAgain("AAAAAAAA"));
      assert.equal(ScriptRegistry.statuses.get("AAAAAAAA"), "requested");

      ScriptRegistry.defineLoaded(deps);

      sinon.assert.calledTwice(define);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      sinon.assert.notCalled(failureHandler);
      sinon.assert.notCalled(loadHandler);
    });

    it("does nothing once the script's define function was dropped", () => {
      arrive("AAAAAAAA");

      assert.isTrue(ScriptRegistry.dropDefineFunction("AAAAAAAA"));
      assert.isFalse(ScriptRegistry.dropDefineFunction("AAAAAAAA"));

      assert.isFalse(ScriptRegistry.runAgain("AAAAAAAA"));
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.deepStrictEqual(globalThis.Hologram.pendingScripts, []);
    });
  });

  describe("whenLoaded()", () => {
    const scriptA = {digest: "AAAAAAAA", path: "/hologram/chunk-AAAAAAAA.js"};
    const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

    // Lets the continuations of the promises settled so far run.
    const flushPromises = () =>
      new Promise((resolve) => setTimeout(resolve, 0));

    it("forgets a promise once it is settled", async () => {
      ScriptRegistry.request([scriptA, scriptB]);

      const promise = ScriptRegistry.whenLoaded(["AAAAAAAA"]);
      const otherPromise = ScriptRegistry.whenLoaded(["BBBBBBBB"]);

      arrive("AAAAAAAA");
      await promise;

      assert.deepStrictEqual(
        ScriptRegistry.waiters.map((waiter) => waiter.digests),
        [["BBBBBBBB"]],
      );

      arrive("BBBBBBBB");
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

      ScriptRegistry.request([scriptA, scriptB]);
      ScriptRegistry.whenLoaded(["AAAAAAAA", "BBBBBBBB"]).then(onResolved);

      arrive("AAAAAAAA");
      await flushPromises();

      sinon.assert.notCalled(onResolved);

      arrive("BBBBBBBB");
      await flushPromises();

      sinon.assert.calledOnce(onResolved);
    });

    it("resolves for a kept script once it's requested and defined, and not before", async () => {
      const onResolved = sinon.spy();

      ScriptRegistry.markRequested([scriptA]);
      ScriptRegistry.outdateScripts();
      arrive("AAAAAAAA");

      ScriptRegistry.whenLoaded(["AAAAAAAA"]).then(onResolved);
      await flushPromises();

      sinon.assert.notCalled(onResolved);

      ScriptRegistry.request([scriptA]);
      ScriptRegistry.defineLoaded(deps);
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

      ScriptRegistry.request([scriptA, scriptB]);
      ScriptRegistry.whenLoaded(["AAAAAAAA", "BBBBBBBB"]).catch(onRejected);
      ScriptRegistry.whenLoaded(["AAAAAAAA"]).then(onOtherResolved);

      const failedScript = requestedScripts().find(
        (script) => script.getAttribute("src") === scriptB.path,
      );

      assert.lengthOf(
        errorsRaisedLater(() => failedScript.onerror()),
        1,
      );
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
