"use strict";

import {
  assert,
  assertRaisedLater,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import AwaitedReplies from "../../assets/js/awaited_replies.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageCodeRetry from "../../assets/js/page_code_retry.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageFailureNotice from "../../assets/js/page_failure_notice.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("PageCode", () => {
  const pageModule = Type.alias("Hologram.Test.Fixtures.PageCodePage");

  let originalAssetManifest,
    originalChunkDigests,
    originalChunksDigest,
    originalFailureHandler;

  // The tests set the statuses and paths of scripts and the digests the mount waits for, and all of
  // them are shared with the other test files.
  beforeEach(() => {
    originalAssetManifest = globalThis.Hologram.assetManifest;
    originalChunkDigests = PageCode.chunkDigests;
    originalChunksDigest = globalThis.Hologram.chunksDigest;
    originalFailureHandler = ScriptRegistry.failureHandler;

    PageCode.chunkDigests = new Set();

    ScriptRegistry.failureHandler = (digest, path, isFetchFailure) =>
      PageCode.handleScriptFailure(digest, path, isFetchFailure);
  });

  afterEach(() => {
    globalThis.Hologram.assetManifest = originalAssetManifest;
    PageCode.chunkDigests = originalChunkDigests;
    globalThis.Hologram.chunksDigest = originalChunksDigest;
    PageCodeRetry.reset();
    ScriptRegistry.failureHandler = originalFailureHandler;

    ScriptRegistry.paths.clear();
    ScriptRegistry.statuses.clear();
    MountGate.cancel();
    MountGate.require([]);
  });

  const itReadsBundleDigest = (method, staticPath) => {
    it("reads the digest from the path the asset manifest names", () => {
      globalThis.Hologram.assetManifest = {
        [staticPath]: `/${staticPath.replace(".js", "-abc123.js")}`,
      };

      assert.equal(PageCode[method](), "abc123");
    });

    it("is null when the asset manifest doesn't name the bundle", () => {
      globalThis.Hologram.assetManifest = {};

      assert.isNull(PageCode[method]());
    });

    it("is null when the document has no asset manifest", () => {
      globalThis.Hologram.assetManifest = undefined;

      assert.isNull(PageCode[method]());
    });

    it("is null when the path carries no digest", () => {
      globalThis.Hologram.assetManifest = {[staticPath]: "/bundle.js"};

      assert.isNull(PageCode[method]());
    });
  };

  it("chunkBundlePath()", () => {
    assert.equal(
      PageCode.chunkBundlePath("AAAAAAAA"),
      "/hologram/chunk-AAAAAAAA.js",
    );
  });

  describe("chunksDigest()", () => {
    it("returns the digest the boot data brought", () => {
      globalThis.Hologram.chunksDigest = "my_chunks_digest";

      assert.equal(PageCode.chunksDigest(), "my_chunks_digest");
    });

    it("is null when the boot data brought none", () => {
      globalThis.Hologram.chunksDigest = undefined;

      assert.isNull(PageCode.chunksDigest());
    });
  });

  describe("dataModelBundleDigest()", () => {
    itReadsBundleDigest("dataModelBundleDigest", "hologram/data-model.js");
  });

  describe("defineDataModel()", () => {
    let originalSync;

    // The document's state is stubbed on the document itself, over the one jsdom's prototype gives.
    const stubReadyState = (readyState) =>
      Object.defineProperty(document, "readyState", {
        configurable: true,
        get: () => readyState,
      });

    const runBundle = (define) => {
      globalThis.Hologram.pendingDataModel = define;
      document.dispatchEvent(new CustomEvent("hologram:dataModelLoaded"));
    };

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;
      delete globalThis.Hologram.sync;
    });

    afterEach(() => {
      delete document.readyState;
      delete globalThis.Hologram.pendingDataModel;
      globalThis.Hologram.sync = originalSync;
    });

    // A build without a data layer, whose runtime sets the constants to null itself.
    it("resolves at once when the runtime set the constants to null", async () => {
      globalThis.Hologram.sync = null;
      globalThis.Hologram.pendingDataModel = sinon.spy();

      await PageCode.defineDataModel();

      assert.isNull(globalThis.Hologram.sync);
      sinon.assert.notCalled(globalThis.Hologram.pendingDataModel);
    });

    it("resolves at once when the constants are set already", async () => {
      const sync = {dataModelDigest: "my_data_model_digest"};
      globalThis.Hologram.sync = sync;

      await PageCode.defineDataModel();

      assert.equal(globalThis.Hologram.sync, sync);
    });

    it("defines the data model from a bundle that ran before the runtime", async () => {
      stubReadyState("interactive");

      const define = sinon.spy((deps) => {
        globalThis.Hologram.sync = {model: {}, type: deps.Type};
      });

      globalThis.Hologram.pendingDataModel = define;

      await PageCode.defineDataModel();

      sinon.assert.calledOnce(define);
      assert.equal(globalThis.Hologram.sync.type, Type);
      assert.isUndefined(globalThis.Hologram.pendingDataModel);
    });

    // A bundle that ran before the document finished loading has left its function behind.
    it("defines the data model from a bundle that ran before, once the document has loaded", async () => {
      stubReadyState("complete");
      globalThis.Hologram.pendingDataModel = () => {
        globalThis.Hologram.sync = {dataModelDigest: "my_data_model_digest"};
      };

      await PageCode.defineDataModel();

      assert.deepStrictEqual(globalThis.Hologram.sync, {
        dataModelDigest: "my_data_model_digest",
      });
    });

    it("waits for a bundle that runs after the runtime", async () => {
      stubReadyState("interactive");

      let isSettled = false;

      const promise = PageCode.defineDataModel().then(() => {
        isSettled = true;
      });

      await waitForEventLoop();

      assert.isFalse(isSettled);
      assert.isUndefined(globalThis.Hologram.sync);

      runBundle((deps) => {
        globalThis.Hologram.sync = {type: deps.Type};
      });

      await promise;

      assert.equal(globalThis.Hologram.sync.type, Type);
      assert.isUndefined(globalThis.Hologram.pendingDataModel);
    });

    it("stops listening once the data model is defined", async () => {
      stubReadyState("interactive");

      const promise = PageCode.defineDataModel();
      runBundle(() => (globalThis.Hologram.sync = {}));
      await promise;

      const define = sinon.spy();
      runBundle(define);
      window.dispatchEvent(new Event("load"));

      sinon.assert.notCalled(define);
    });

    // The bundle could not be fetched, or the document names none.
    it("rejects when the document has loaded without the bundle", async () => {
      stubReadyState("complete");

      try {
        await PageCode.defineDataModel();
        assert.fail("expected a rejection");
      } catch (error) {
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "Failed to load the data model bundle");
      }

      assert.isUndefined(globalThis.Hologram.sync);
    });

    it("rejects when the document finishes loading before the bundle came", async () => {
      stubReadyState("interactive");

      const promise = PageCode.defineDataModel();
      window.dispatchEvent(new Event("load"));

      try {
        await promise;
        assert.fail("expected a rejection");
      } catch (error) {
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "Failed to load the data model bundle");
      }
    });

    it("rejects with the error the bundle's function raises", async () => {
      stubReadyState("interactive");

      const error = new Error("my_error");

      globalThis.Hologram.pendingDataModel = () => {
        throw error;
      };

      try {
        await PageCode.defineDataModel();
        assert.fail("expected a rejection");
      } catch (caught) {
        assert.equal(caught, error);
      }
    });
  });

  describe("defineLoadedScripts()", () => {
    let originalPendingScripts;

    const announce = (digest, define) =>
      globalThis.Hologram.pendingScripts.push({define: define, digest: digest});

    beforeEach(() => {
      originalPendingScripts = globalThis.Hologram.pendingScripts;
      globalThis.Hologram.pendingScripts = [];
    });

    afterEach(() => {
      globalThis.Hologram.pendingScripts = originalPendingScripts;
    });

    it("defines the scripts with the runtime's classes", () => {
      const define = sinon.spy();
      announce("AAAAAAAA", define);

      PageCode.defineLoadedScripts();

      sinon.assert.calledOnce(define);
      assert.equal(define.firstCall.args[0].Type, Type);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
    });

    it("runs the waiting mount once the last script it waits for is defined", () => {
      const mount = sinon.spy();

      MountGate.require(["AAAAAAAA", "BBBBBBBB"]);
      MountGate.mountWhenReady(mount);

      announce("AAAAAAAA", () => {});
      PageCode.defineLoadedScripts();

      sinon.assert.notCalled(mount);

      announce("BBBBBBBB", () => {});
      PageCode.defineLoadedScripts();

      sinon.assert.calledOnce(mount);
    });

    it("runs the waiting mount and raises when the definitions of another script raise", () => {
      const error = new Error("my_error");
      const mount = sinon.spy();

      MountGate.require(["BBBBBBBB"]);
      MountGate.mountWhenReady(mount);

      announce("AAAAAAAA", () => {
        throw error;
      });

      announce("BBBBBBBB", () => {});

      let raisedError = null;

      try {
        PageCode.defineLoadedScripts();
      } catch (caught) {
        raisedError = caught;
      }

      assert.equal(raisedError, error);
      sinon.assert.calledOnce(mount);
    });

    it("raises the definition's error first and the mount's in a later task", () => {
      const defineError = new Error("my_define_error");
      const mountError = new Error("my_mount_error");
      const clock = sinon.useFakeTimers();

      try {
        MountGate.require(["BBBBBBBB"]);

        MountGate.mountWhenReady(() => {
          throw mountError;
        });

        announce("AAAAAAAA", () => {
          throw defineError;
        });

        announce("BBBBBBBB", () => {});

        let raisedError = null;

        try {
          PageCode.defineLoadedScripts();
        } catch (caught) {
          raisedError = caught;
        }

        assert.equal(raisedError, defineError);
        assert.throws(() => clock.runAll(), "my_mount_error");
      } finally {
        clock.restore();
      }
    });
  });

  describe("handleScriptFailure()", () => {
    let clock, isRestoreWaitingForStub, originalDeadEpochs;

    const isNoticeShown = () =>
      document.getElementById("hologram-page-failure-notice") !== null;

    beforeEach(() => {
      clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      originalDeadEpochs = PageEpochs.deadEpochs;
      PageEpochs.deadEpochs = new Set();

      isRestoreWaitingForStub = sinon.stub(BackForward, "isRestoreWaitingFor");
    });

    afterEach(() => {
      isRestoreWaitingForStub.restore();
      PageEpochs.deadEpochs = originalDeadEpochs;
      AwaitedReplies.beforeunloadAt = null;
      PageCodeRetry.reset();
      PageFailureNotice.reset();
      clock.restore();

      // The one a tick of the clock had fetched again.
      document.head.querySelector(`script[src="${path}"]`)?.remove();
    });

    const path = "/hologram/chunk-AAAAAAAA.js";

    const assertMountGivenUp = () => {
      assert.isNull(MountGate.pendingMount);

      assert.deepStrictEqual(Array.from(PageEpochs.deadEpochs), [
        PageEpochs.latest(),
      ]);

      assert.equal(PageCodeRetry.entries.size, 0);
    };

    it("has a script the mount waits for fetched again when it couldn't be fetched", () => {
      const mount = () => {};

      isRestoreWaitingForStub.returns(true);

      MountGate.require(["AAAAAAAA"]);
      MountGate.mountWhenReady(mount);

      assert.isFalse(PageCode.handleScriptFailure("AAAAAAAA", path, true));

      assert.equal(MountGate.pendingMount, mount);
      assert.equal(PageEpochs.deadEpochs.size, 0);
      assert.equal(PageCodeRetry.entries.get("AAAAAAAA").attempts, 1);
    });

    it("answers true for a script that still couldn't be fetched when fetched again", () => {
      MountGate.require(["AAAAAAAA"]);

      assert.isFalse(PageCode.handleScriptFailure("AAAAAAAA", path, true));
      assert.isTrue(PageCode.handleScriptFailure("AAAAAAAA", path, true));
      assert.isTrue(PageCode.handleScriptFailure("AAAAAAAA", path, true));
    });

    it("gives up the mount that waits for the script when it couldn't run or be defined", () => {
      isRestoreWaitingForStub.returns(true);

      MountGate.require(["AAAAAAAA"]);
      MountGate.mountWhenReady(() => {});

      assert.isFalse(PageCode.handleScriptFailure("AAAAAAAA", path, false));

      assertMountGivenUp();
    });

    it("gives up the mount that waits for the script when the epoch is dead", () => {
      PageEpochs.markDead(PageEpochs.latest());

      MountGate.require(["AAAAAAAA"]);
      MountGate.mountWhenReady(() => {});

      assert.isFalse(PageCode.handleScriptFailure("AAAAAAAA", path, true));

      assertMountGivenUp();
    });

    it("gives up the mount that waits for the script when a snapshot waits to be restored", () => {
      BackForward.restoreEpoch = PageEpochs.latest();

      MountGate.require(["AAAAAAAA"]);
      MountGate.mountWhenReady(() => {});

      try {
        assert.isFalse(PageCode.handleScriptFailure("AAAAAAAA", path, true));
      } finally {
        BackForward.restoreEpoch = null;
      }

      assertMountGivenUp();
    });

    for (const isWaiting of [true, false]) {
      it(`answers ${isWaiting} for a script the mount doesn't wait for when ${isWaiting ? "a" : "no"} restore waits for it`, () => {
        const mount = () => {};

        isRestoreWaitingForStub.withArgs("BBBBBBBB").returns(isWaiting);

        MountGate.require(["AAAAAAAA"]);
        MountGate.mountWhenReady(mount);

        assert.equal(
          PageCode.handleScriptFailure(
            "BBBBBBBB",
            "/hologram/chunk-BBBBBBBB.js",
            true,
          ),
          isWaiting,
        );

        assert.equal(MountGate.pendingMount, mount);
        assert.equal(PageEpochs.deadEpochs.size, 0);
        assert.equal(PageCodeRetry.entries.size, 0);
        assert.isFalse(isNoticeShown());
      });
    }

    it("tells the person when the script couldn't be fetched a second time", () => {
      MountGate.require(["AAAAAAAA"]);

      PageCode.handleScriptFailure("AAAAAAAA", path, true);
      assert.isFalse(isNoticeShown());

      PageCode.handleScriptFailure("AAAAAAAA", path, true);
      assert.isTrue(isNoticeShown());
    });

    // Firefox fails the requests right after beforeunload.
    it("tells the person nothing while they are leaving, and tells them at the next failure when they stay", () => {
      MountGate.require(["AAAAAAAA"]);
      PageCode.handleScriptFailure("AAAAAAAA", path, true);

      AwaitedReplies.noteBeforeunload();

      assert.isTrue(PageCode.handleScriptFailure("AAAAAAAA", path, true));
      assert.isFalse(isNoticeShown());

      clock.tick(5001);

      PageCode.handleScriptFailure("AAAAAAAA", path, true);
      assert.isTrue(isNoticeShown());
    });

    it("tells the person at once when the script couldn't run or be defined", () => {
      MountGate.require(["AAAAAAAA"]);

      PageCode.handleScriptFailure("AAAAAAAA", path, false);

      assert.isTrue(isNoticeShown());
    });

    // The entry is loaded afresh.
    for (const isFetchFailure of [true, false]) {
      it(`tells the person nothing when a snapshot waits to be restored and the script couldn't ${isFetchFailure ? "be fetched" : "run or be defined"}`, () => {
        BackForward.restoreEpoch = PageEpochs.latest();
        MountGate.require(["AAAAAAAA"]);

        try {
          PageCode.handleScriptFailure("AAAAAAAA", path, isFetchFailure);
          PageCode.handleScriptFailure("AAAAAAAA", path, isFetchFailure);
        } finally {
          BackForward.restoreEpoch = null;
        }

        assert.isFalse(isNoticeShown());
      });
    }

    it("gives up the actions held for the first mount once the epoch is dead", () => {
      const giveUpStub = sinon
        .stub(ActionScheduler, "giveUpPendingJsInterop")
        .callsFake(() => assert.isTrue(PageEpochs.isLeft(PageEpochs.latest())));

      try {
        MountGate.require(["AAAAAAAA"]);

        PageCode.handleScriptFailure("AAAAAAAA", path, true);
        sinon.assert.notCalled(giveUpStub);

        PageCode.handleScriptFailure("AAAAAAAA", path, false);
        sinon.assert.calledOnce(giveUpStub);
      } finally {
        giveUpStub.restore();
      }
    });
  });

  // The modules registered can't be taken out, so the one used here is used by no other test.
  it("isPageModuleRegistered(), registerPageModule()", () => {
    const registeredModule = Type.alias(
      "Hologram.Test.Fixtures.PageCodeRegisteredPage",
    );

    assert.isFalse(PageCode.isPageModuleRegistered(registeredModule));

    PageCode.registerPageModule(registeredModule);

    // Another term of the same module.
    assert.isTrue(
      PageCode.isPageModuleRegistered(
        Type.alias("Hologram.Test.Fixtures.PageCodeRegisteredPage"),
      ),
    );

    assert.isFalse(PageCode.isPageModuleRegistered(pageModule));
  });

  it("noteChunks()", () => {
    PageCode.noteChunks(["AAAAAAAA", "BBBBBBBB"]);
    PageCode.noteChunks(["BBBBBBBB", "CCCCCCCC"]);

    assert.deepStrictEqual(Array.from(PageCode.chunkDigests), [
      "AAAAAAAA",
      "BBBBBBBB",
      "CCCCCCCC",
    ]);
  });

  it("pageBundlePath()", () => {
    assert.equal(
      PageCode.pageBundlePath(pageModule, "AAAAAAAA"),
      "/hologram/page-Hologram.Test.Fixtures.PageCodePage-AAAAAAAA.js",
    );
  });

  describe("loadedChunkDigests()", () => {
    it("lists the chunks the tab was told of that have loaded", () => {
      const chunkDigests = PageCode.chunkDigests;
      PageCode.chunkDigests = new Set(["AAAAAAAA", "BBBBBBBB", "CCCCCCCC"]);
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");
      ScriptRegistry.statuses.set("BBBBBBBB", "pending");
      ScriptRegistry.statuses.set("DDDDDDDD", "loaded");

      try {
        assert.deepStrictEqual(PageCode.loadedChunkDigests(), ["AAAAAAAA"]);
      } finally {
        PageCode.chunkDigests = chunkDigests;
        ScriptRegistry.statuses.clear();
      }
    });
  });

  describe("requestChunks()", () => {
    const chunkScripts = () =>
      Array.from(
        document.head.querySelectorAll("script[src^='/hologram/chunk-']"),
      );

    afterEach(() => {
      chunkScripts().forEach((script) => script.remove());
      ScriptRegistry.statuses.clear();
    });

    it("fetches each chunk from the path its digest names", () => {
      PageCode.requestChunks(["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(
        chunkScripts().map((script) => script.getAttribute("src")),
        ["/hologram/chunk-AAAAAAAA.js", "/hologram/chunk-BBBBBBBB.js"],
      );

      assert.deepStrictEqual(Array.from(ScriptRegistry.statuses), [
        ["AAAAAAAA", "requested"],
        ["BBBBBBBB", "requested"],
      ]);
    });

    it("passes over a chunk the tab has", () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      PageCode.requestChunks(["AAAAAAAA"]);

      assert.deepStrictEqual(chunkScripts(), []);
    });

    it("raises when a chunk fails to load", () => {
      PageCode.requestChunks(["AAAAAAAA"]);

      const [script] = chunkScripts();

      assertRaisedLater(
        () => script.onerror(),
        HologramRuntimeError,
        "Failed to load script: /hologram/chunk-AAAAAAAA.js",
      );

      assert.equal(ScriptRegistry.statuses.get("AAAAAAAA"), "failed");
    });
  });

  describe("requestPageBundle()", () => {
    const pageScripts = () =>
      Array.from(
        document.head.querySelectorAll("script[src^='/hologram/page-']"),
      );

    afterEach(() => {
      pageScripts().forEach((script) => script.remove());
      LiveReload.requestedPageDigests.delete(pageModule.value);
    });

    it("fetches the page's bundle and records the request for live reload", () => {
      PageCode.requestPageBundle(pageModule, "AAAAAAAA");

      assert.deepStrictEqual(
        pageScripts().map((script) => script.getAttribute("src")),
        ["/hologram/page-Hologram.Test.Fixtures.PageCodePage-AAAAAAAA.js"],
      );

      assert.equal(ScriptRegistry.statuses.get("AAAAAAAA"), "requested");

      assert.deepStrictEqual(
        Array.from(LiveReload.requestedPageDigests.get(pageModule.value)),
        ["AAAAAAAA"],
      );
    });
  });

  describe("runtimeDigest()", () => {
    itReadsBundleDigest("runtimeDigest", "hologram/runtime.js");
  });
});
