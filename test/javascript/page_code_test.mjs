"use strict";

import {
  assert,
  assertRaisedLater,
  defineRuntimeGlobals,
  errorsRaisedLater,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import BackForward from "../../assets/js/back_forward.mjs";
import DroppedFileRegistry from "../../assets/js/dropped_file_registry.mjs";
import ERTS from "../../assets/js/erts.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Inspector from "../../assets/js/inspector.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("PageCode", () => {
  const pageModule = Type.alias("Hologram.Test.Fixtures.PageCodePage");

  let originalAssetManifest,
    originalBuildDigest,
    originalChunkDigests,
    originalChunksDigest,
    originalFailureHandler,
    originalMountedChunkDigests,
    originalPageBuild,
    originalSharedPageCodeDigests;

  // The tests set the statuses and paths of scripts and the digests the mount waits for, and all of
  // them are shared with the other test files.
  beforeEach(() => {
    originalAssetManifest = globalThis.Hologram.assetManifest;
    originalBuildDigest = globalThis.Hologram.buildDigest;
    originalChunkDigests = PageCode.chunkDigests;
    originalChunksDigest = globalThis.Hologram.chunksDigest;
    originalFailureHandler = ScriptRegistry.failureHandler;

    originalMountedChunkDigests = PageCode.mountedChunkDigests;
    originalPageBuild = PageCode.pageBuild;
    originalSharedPageCodeDigests = ScriptRegistry.sharedPageCodeDigests;

    PageCode.chunkDigests = new Set();
    PageCode.mountedChunkDigests = new Map();
    PageCode.pageBuild = null;
    ScriptRegistry.sharedPageCodeDigests = new Set();

    ScriptRegistry.failureHandler = (digest) =>
      PageCode.handleScriptFailure(digest);
  });

  afterEach(() => {
    globalThis.Hologram.assetManifest = originalAssetManifest;
    globalThis.Hologram.buildDigest = originalBuildDigest;
    PageCode.chunkDigests = originalChunkDigests;
    globalThis.Hologram.chunksDigest = originalChunksDigest;
    PageCode.mountedChunkDigests = originalMountedChunkDigests;
    PageCode.pageBuild = originalPageBuild;
    ScriptRegistry.failureHandler = originalFailureHandler;
    ScriptRegistry.sharedPageCodeDigests = originalSharedPageCodeDigests;

    ScriptRegistry.paths.clear();
    ScriptRegistry.reportedLoads.clear();
    ScriptRegistry.unsettledRequests.clear();
    ScriptRegistry.defineFunctions.clear();
    ScriptRegistry.neededDigests.clear();
    ScriptRegistry.outdatedDigests.clear();
    ScriptRegistry.statuses.clear();
    ScriptRegistry.waiters = [];
    MountGate.cancel();
    MountGate.require([]);
    delete globalThis.Hologram.pendingScripts;

    document.head
      .querySelectorAll("script[src^='/hologram/']")
      .forEach((script) => script.remove());
  });

  // Has the script with the given digest run, and what it announces defined.
  const arrive = (digest, define = () => null) => {
    globalThis.Hologram.pendingScripts = [{define: define, digest: digest}];
    PageCode.defineLoadedScripts();
  };

  const scriptPaths = () =>
    Array.from(document.head.querySelectorAll("script[src^='/hologram/']")).map(
      (script) => script.getAttribute("src"),
    );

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

  // Both digests of the build of the last page the server described are read the same way.
  const itReadsPageBuildDigest = (method, field) => {
    it("returns the document's digest before a navigation", () => {
      globalThis.Hologram[field] = "document_digest";

      assert.equal(PageCode[method](), "document_digest");
    });

    it("is null before a navigation when the boot data brought none", () => {
      globalThis.Hologram[field] = undefined;

      assert.isNull(PageCode[method]());
    });

    it("returns the digest of the last payload taken, also one of an older build", () => {
      globalThis.Hologram[field] = "document_digest";

      PageCode.takePageBuild({[field]: "newer_digest"});
      assert.equal(PageCode[method](), "newer_digest");

      PageCode.takePageBuild({[field]: "document_digest"});
      assert.equal(PageCode[method](), "document_digest");
    });

    it("is null after a payload that names none", () => {
      globalThis.Hologram[field] = "document_digest";

      PageCode.takePageBuild({});

      assert.isNull(PageCode[method]());
    });
  };

  describe("buildDigest()", () => {
    itReadsPageBuildDigest("buildDigest", "buildDigest");
  });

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

    it("is still the document's after a navigation", () => {
      globalThis.Hologram.chunksDigest = "my_chunks_digest";

      PageCode.takePageBuild({
        buildDigest: "other_build_digest",
        chunksDigest: "other_chunks_digest",
      });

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
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(globalThis.Hologram.sync.type, Type);
      assert.isUndefined(globalThis.Hologram.pendingDataModel);
    });

    // The rest of what the scripts take is in the statement each of them starts with (see @script_deps
    // in lib/hologram/compiler.ex).
    it("hands over the classes that a single script takes", async () => {
      stubReadyState("interactive");

      const define = sinon.stub();
      globalThis.Hologram.pendingDataModel = define;

      await PageCode.defineDataModel();

      sinon.assert.calledOnceWithExactly(
        define,
        sinon.match({DroppedFileRegistry, Inspector}),
      );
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

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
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

    it("rejects when the document has loaded without the bundle", async () => {
      stubReadyState("complete");

      try {
        await PageCode.defineDataModel();
        assert.fail("expected a rejection");
      } catch (error) {
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(
          error.message,
          "Failed to load the data model bundle: the page has no script tag for it",
        );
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
        assert.equal(
          error.message,
          "Failed to load the data model bundle: the page has no script tag for it",
        );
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

  describe("definePendingDataModel()", () => {
    let originalSync;

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;
      delete globalThis.Hologram.sync;
    });

    afterEach(() => {
      delete globalThis.Hologram.pendingDataModel;
      globalThis.Hologram.sync = originalSync;
    });

    it("defines the data model with the runtime's classes, once", () => {
      globalThis.Hologram.pendingDataModel = (deps) => {
        globalThis.Hologram.sync = {type: deps.Type};
      };

      PageCode.definePendingDataModel();

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(globalThis.Hologram.sync.type, Type);
      assert.isUndefined(globalThis.Hologram.pendingDataModel);
    });

    describe("when the bundle left no function behind", () => {
      const bundlePath = "/hologram/data-model-DDDDDDDD.js";
      const bundleUrl = `https://my-host.com/my-app${bundlePath}`;
      const otherUrl = "https://my-host.com/hologram/chunk-CCCCCCCC.js";

      // The whole message, as chai takes a string for a part of it.
      const assertRaises = (message) => {
        let error = null;

        try {
          PageCode.definePendingDataModel();
        } catch (caught) {
          error = caught;
        }

        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, message);
      };

      // The afterEach hook of the file takes it out.
      const addBundleScript = () => {
        const script = document.createElement("script");
        script.setAttribute("src", bundlePath);
        document.head.appendChild(script);
      };

      // The asset manifest is read after the data model is defined, so a page has none yet.
      beforeEach(() => {
        delete globalThis.Hologram.assetManifest;
        globalThis.Hologram._failedScripts = [];
        globalThis.Hologram._loadedScripts = [];
      });

      afterEach(() => {
        delete globalThis.Hologram._failedScripts;
        delete globalThis.Hologram._loadedScripts;
      });

      it("names the URL the browser couldn't load", () => {
        addBundleScript();
        globalThis.Hologram._failedScripts = [otherUrl, bundleUrl];

        assertRaises(
          `Failed to load the data model bundle: the browser couldn't load ${bundleUrl}`,
        );
      });

      it("names the script that loaded but didn't define the data model", () => {
        addBundleScript();
        globalThis.Hologram._failedScripts = [otherUrl];
        globalThis.Hologram._loadedScripts = [otherUrl, bundleUrl];

        assertRaises(
          `Failed to load the data model bundle: ${bundleUrl} loaded but didn't define the data model`,
        );
      });

      it("says that the page has no script tag for it", () => {
        globalThis.Hologram._failedScripts = [otherUrl];
        globalThis.Hologram._loadedScripts = [otherUrl];

        assertRaises(
          "Failed to load the data model bundle: the page has no script tag for it",
        );
      });

      it("passes over a recorded src that isn't a URL", () => {
        globalThis.Hologram._failedScripts = ["http://[", bundleUrl];

        assertRaises(
          `Failed to load the data model bundle: the browser couldn't load ${bundleUrl}`,
        );
      });

      it("gives no reason when the page has the script tag and nothing was recorded for it", () => {
        addBundleScript();

        assertRaises("Failed to load the data model bundle");
      });

      it("gives no reason in a worker, which has no document and no record", () => {
        delete globalThis.Hologram._failedScripts;
        delete globalThis.Hologram._loadedScripts;
        globalThis.Hologram.assetManifest = {
          "hologram/data-model.js": bundlePath,
        };

        const originalDocument = globalThis.document;
        delete globalThis.document;

        try {
          assertRaises("Failed to load the data model bundle");
        } finally {
          globalThis.document = originalDocument;
        }
      });

      // InitialScripts.track() replays them later.
      it("leaves what the shell recorded as it was", () => {
        const failedScripts = [otherUrl, bundleUrl];
        const loadedScripts = [otherUrl];
        globalThis.Hologram._failedScripts = failedScripts;
        globalThis.Hologram._loadedScripts = loadedScripts;

        assertRaises(
          `Failed to load the data model bundle: the browser couldn't load ${bundleUrl}`,
        );

        assert.equal(globalThis.Hologram._failedScripts, failedScripts);
        assert.equal(globalThis.Hologram._loadedScripts, loadedScripts);
        assert.deepStrictEqual(failedScripts, [otherUrl, bundleUrl]);
        assert.deepStrictEqual(loadedScripts, [otherUrl]);
      });
    });

    it("raises the error the bundle's function raises", () => {
      globalThis.Hologram.pendingDataModel = () => {
        throw new Error("my_error");
      };

      assert.throws(() => PageCode.definePendingDataModel(), "my_error");
    });

    it("tells newAtomHook of none of the bundle's atoms", () => {
      Type.newAtomHook = sinon.spy();

      globalThis.Hologram.pendingDataModel = () =>
        Type.atom("page_code_test_data_model_atom");

      try {
        PageCode.definePendingDataModel();
        sinon.assert.notCalled(Type.newAtomHook);
      } finally {
        Type.newAtomHook = null;
      }
    });
  });

  describe("definePendingScripts()", () => {
    let originalPendingScripts;

    beforeEach(() => {
      originalPendingScripts = globalThis.Hologram.pendingScripts;
    });

    afterEach(() => {
      globalThis.Hologram.pendingScripts = originalPendingScripts;
    });

    it("defines the scripts with the runtime's classes, without running the waiting mount", () => {
      const define = sinon.spy();
      const mount = sinon.spy();

      MountGate.require(["AAAAAAAA"]);
      MountGate.mountWhenReady(mount);

      globalThis.Hologram.pendingScripts = [
        {define: define, digest: "AAAAAAAA"},
      ];

      PageCode.definePendingScripts();

      sinon.assert.calledOnce(define);
      assert.equal(define.firstCall.args[0].Type, Type);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      sinon.assert.notCalled(mount);
    });

    it("raises the first error of a definition", () => {
      globalThis.Hologram.pendingScripts = ["my_error_1", "my_error_2"].map(
        (message, index) => ({
          define: () => {
            throw new Error(message);
          },
          digest: `digest_${index}`,
        }),
      );

      assert.throws(() => PageCode.definePendingScripts(), "my_error_1");
    });

    it("tells newAtomHook of the atoms when a definition raises", () => {
      const hook = sinon.spy();
      Type.newAtomHook = hook;

      try {
        globalThis.Hologram.pendingScripts = [
          {
            digest: "digest_1",
            define: () => {
              Type.atom("page_code_test_raising_script_atom");
              throw new Error("my_error");
            },
          },
        ];

        assert.throws(() => PageCode.definePendingScripts(), "my_error");

        sinon.assert.calledOnceWithExactly(
          hook,
          "page_code_test_raising_script_atom",
        );
      } finally {
        Type.newAtomHook = null;
      }
    });

    it("tells newAtomHook of none of the scripts' atoms", () => {
      Type.newAtomHook = sinon.spy();

      globalThis.Hologram.pendingScripts = [
        {define: () => Type.atom("page_code_test_atom"), digest: "AAAAAAAA"},
      ];

      try {
        PageCode.definePendingScripts();
        sinon.assert.notCalled(Type.newAtomHook);
      } finally {
        Type.newAtomHook = null;
      }
    });
  });

  describe("handleScriptFailure()", () => {
    let isRestoreWaitingForStub, originalDeadEpochs;

    beforeEach(() => {
      originalDeadEpochs = PageEpochs.deadEpochs;
      PageEpochs.deadEpochs = new Set();

      isRestoreWaitingForStub = sinon.stub(BackForward, "isRestoreWaitingFor");
    });

    afterEach(() => {
      isRestoreWaitingForStub.restore();
      PageEpochs.deadEpochs = originalDeadEpochs;
    });

    it("gives up the mount that waits for the script", () => {
      isRestoreWaitingForStub.returns(true);

      MountGate.require(["AAAAAAAA"]);
      MountGate.mountWhenReady(() => {});

      assert.isFalse(PageCode.handleScriptFailure("AAAAAAAA"));

      assert.isNull(MountGate.pendingMount);

      assert.deepStrictEqual(Array.from(PageEpochs.deadEpochs), [
        PageEpochs.latest(),
      ]);
    });

    for (const isWaiting of [true, false]) {
      it(`answers ${isWaiting} for a script the mount doesn't wait for when ${isWaiting ? "a" : "no"} restore waits for it`, () => {
        const mount = () => {};

        isRestoreWaitingForStub.withArgs("BBBBBBBB").returns(isWaiting);

        MountGate.require(["AAAAAAAA"]);
        MountGate.mountWhenReady(mount);

        assert.equal(PageCode.handleScriptFailure("BBBBBBBB"), isWaiting);

        assert.equal(MountGate.pendingMount, mount);
        assert.equal(PageEpochs.deadEpochs.size, 0);
      });
    }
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

  it("noteMountedChunks()", () => {
    const otherPageModule = Type.alias("Hologram.Test.Fixtures.OtherPage");

    PageCode.noteMountedChunks(pageModule, ["AAAAAAAA", "BBBBBBBB"]);
    PageCode.noteMountedChunks(otherPageModule, []);
    PageCode.noteMountedChunks(pageModule, ["BBBBBBBB", "CCCCCCCC"]);

    assert.deepStrictEqual(
      PageCode.mountedChunkDigests,
      new Map([
        [
          "Elixir.Hologram.Test.Fixtures.PageCodePage",
          new Set(["AAAAAAAA", "BBBBBBBB", "CCCCCCCC"]),
        ],
        ["Elixir.Hologram.Test.Fixtures.OtherPage", new Set()],
      ]),
    );
  });

  describe("outdateScripts()", () => {
    it("outdates every script the tab knows", () => {
      arrive("AAAAAAAA");
      PageCode.requestChunks(["BBBBBBBB"]);

      PageCode.outdateScripts();

      assert.isTrue(ScriptRegistry.isOutdated("AAAAAAAA"));
      assert.isTrue(ScriptRegistry.isOutdated("BBBBBBBB"));
    });

    // The other tests have no pool.
    it("tells the pool of workers which scripts became outdated and which are forgotten", () => {
      const originalWorkerPool = ERTS.workerPool;
      const outdateScripts = sinon.spy();
      ERTS.workerPool = {outdateScripts: outdateScripts};

      try {
        arrive("AAAAAAAA");
        PageCode.outdateScripts();
        arrive("BBBBBBBB");
        PageCode.outdateScripts();
        PageCode.outdateScripts();
      } finally {
        ERTS.workerPool = originalWorkerPool;
      }

      assert.deepStrictEqual(outdateScripts.args, [
        [{forgotten: [], outdated: ["AAAAAAAA"]}],
        [{forgotten: [], outdated: ["BBBBBBBB"]}],
        [{forgotten: ["AAAAAAAA"], outdated: []}],
      ]);
    });
  });

  it("pageBundlePath()", () => {
    assert.equal(
      PageCode.pageBundlePath(pageModule, "AAAAAAAA"),
      "/hologram/page-Hologram.Test.Fixtures.PageCodePage-AAAAAAAA.js",
    );
  });

  describe("pageChunksDigest()", () => {
    itReadsPageBuildDigest("pageChunksDigest", "chunksDigest");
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

    it("doesn't define an outdated chunk the tab has again", () => {
      const define = sinon.spy();
      arrive("AAAAAAAA", define);
      PageCode.outdateScripts();

      PageCode.requestChunks(["AAAAAAAA"]);

      sinon.assert.calledOnce(define);
      assert.deepStrictEqual(chunkScripts(), []);
    });

    it("defines a chunk that was set aside before it returns, leaving it outdated", () => {
      const define = sinon.spy();

      PageCode.requestChunks(["AAAAAAAA"]);
      PageCode.outdateScripts();
      arrive("AAAAAAAA", define);

      sinon.assert.notCalled(define);

      PageCode.requestChunks(["AAAAAAAA"]);

      sinon.assert.calledOnce(define);

      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.isTrue(ScriptRegistry.isOutdated("AAAAAAAA"));
      assert.lengthOf(chunkScripts(), 1);
    });

    it("raises outside the call what the definitions of a chunk that was set aside raise", () => {
      const defineError = new Error("my_error");

      PageCode.requestChunks(["AAAAAAAA"]);
      PageCode.outdateScripts();

      arrive("AAAAAAAA", () => {
        throw defineError;
      });

      const errors = errorsRaisedLater(() =>
        PageCode.requestChunks(["AAAAAAAA"]),
      );

      assert.include(errors, defineError);
      assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA"]));
    });
  });

  describe("requestPageBundle()", () => {
    const pageScripts = () =>
      Array.from(
        document.head.querySelectorAll("script[src^='/hologram/page-']"),
      );

    afterEach(() => {
      pageScripts().forEach((script) => script.remove());
      LiveReload.requestedPageDigests.delete(Type.atomToString(pageModule));
    });

    it("fetches the page's bundle and records the request for live reload", () => {
      PageCode.requestPageBundle(pageModule, "AAAAAAAA");

      assert.deepStrictEqual(
        pageScripts().map((script) => script.getAttribute("src")),
        ["/hologram/page-Hologram.Test.Fixtures.PageCodePage-AAAAAAAA.js"],
      );

      assert.equal(ScriptRegistry.statuses.get("AAAAAAAA"), "requested");

      assert.deepStrictEqual(
        Array.from(
          LiveReload.requestedPageDigests.get(Type.atomToString(pageModule)),
        ),
        ["AAAAAAAA"],
      );
    });

    it("defines an outdated bundle again before it returns, with no request", () => {
      const define = sinon.spy();
      arrive("AAAAAAAA", define);
      PageCode.outdateScripts();

      PageCode.requestPageBundle(pageModule, "AAAAAAAA");

      sinon.assert.calledTwice(define);
      assert.equal(define.secondCall.args[0].Type, Type);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
      assert.isFalse(ScriptRegistry.isOutdated("AAAAAAAA"));
      assert.deepStrictEqual(pageScripts(), []);
    });
  });

  describe("requestPageChunks()", () => {
    it("notes the chunks and fetches the ones the tab lacks", () => {
      arrive("AAAAAAAA");

      PageCode.requestPageChunks(["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(Array.from(PageCode.chunkDigests), [
        "AAAAAAAA",
        "BBBBBBBB",
      ]);

      assert.deepStrictEqual(scriptPaths(), ["/hologram/chunk-BBBBBBBB.js"]);
    });

    it("defines the outdated chunks the tab has before it returns, in the order named, and fetches the rest", () => {
      const definedDigests = [];
      const define = (digest) => () => definedDigests.push(digest);

      arrive("AAAAAAAA", define("AAAAAAAA"));
      arrive("BBBBBBBB", define("BBBBBBBB"));
      ScriptRegistry.statuses.set("CCCCCCCC", "requested");
      PageCode.outdateScripts();
      arrive("CCCCCCCC", define("CCCCCCCC"));
      definedDigests.length = 0;

      PageCode.requestPageChunks([
        "CCCCCCCC",
        "BBBBBBBB",
        "DDDDDDDD",
        "AAAAAAAA",
      ]);

      assert.deepStrictEqual(definedDigests, [
        "CCCCCCCC",
        "BBBBBBBB",
        "AAAAAAAA",
      ]);

      assert.deepStrictEqual(scriptPaths(), ["/hologram/chunk-DDDDDDDD.js"]);
    });

    it("leaves a chunk that isn't outdated as it is", () => {
      const define = sinon.spy();
      arrive("AAAAAAAA", define);

      PageCode.requestPageChunks(["AAAAAAAA"]);

      sinon.assert.calledOnce(define);
    });

    it("fetches an outdated chunk that failed and a forgotten one", () => {
      arrive("AAAAAAAA");
      ScriptRegistry.statuses.set("BBBBBBBB", "failed");

      for (let move = 0; move < 3; ++move) {
        PageCode.outdateScripts();
      }

      PageCode.requestPageChunks(["AAAAAAAA", "BBBBBBBB"]);

      assert.deepStrictEqual(scriptPaths(), [
        "/hologram/chunk-AAAAAAAA.js",
        "/hologram/chunk-BBBBBBBB.js",
      ]);
    });

    it("has a late outdated chunk replace nothing until it's named", () => {
      let definedBy = null;
      PageCode.requestChunks(["AAAAAAAA"]);
      PageCode.outdateScripts();
      arrive("BBBBBBBB", () => (definedBy = "BBBBBBBB"));
      arrive("AAAAAAAA", () => (definedBy = "AAAAAAAA"));

      assert.equal(definedBy, "BBBBBBBB");

      PageCode.requestPageChunks(["AAAAAAAA"]);

      assert.equal(definedBy, "AAAAAAAA");
    });

    it("has a chunk still on its way defined when it arrives, with no second request", () => {
      const define = sinon.spy();
      PageCode.requestChunks(["AAAAAAAA"]);
      PageCode.outdateScripts();

      PageCode.requestPageChunks(["AAAAAAAA"]);

      assert.lengthOf(scriptPaths(), 1);

      arrive("AAAAAAAA", define);

      sinon.assert.calledOnce(define);
    });

    it("doesn't run the waiting mount of a navigation that is being replaced", () => {
      const mount = sinon.spy();
      arrive("AAAAAAAA");
      PageCode.outdateScripts();

      MountGate.require(["BBBBBBBB"]);
      MountGate.mountWhenReady(mount);

      MountGate.require(["AAAAAAAA"]);
      PageCode.requestPageChunks(["AAAAAAAA"]);

      sinon.assert.notCalled(mount);
      assert.equal(MountGate.pendingMount, mount);
    });

    it("raises outside the call what a definition raises, with the failure handled and nothing fetched", () => {
      const defineError = new Error("my_error");
      const defineA = sinon.stub();
      const defineB = sinon.spy();
      const originalDeadEpochs = PageEpochs.deadEpochs;
      defineA.onSecondCall().throws(defineError);

      arrive("AAAAAAAA", defineA);
      arrive("BBBBBBBB", defineB);
      PageCode.outdateScripts();
      MountGate.require(["AAAAAAAA", "BBBBBBBB"]);
      PageEpochs.deadEpochs = new Set();

      try {
        const errors = errorsRaisedLater(() =>
          PageCode.requestPageChunks(["AAAAAAAA", "BBBBBBBB"]),
        );

        assert.deepStrictEqual(
          errors.map((error) => error.message),
          ["Failed to define script: /hologram/chunk-AAAAAAAA.js", "my_error"],
        );

        assert.deepStrictEqual(Array.from(PageEpochs.deadEpochs), [
          PageEpochs.latest(),
        ]);
      } finally {
        PageEpochs.deadEpochs = originalDeadEpochs;
      }

      assert.isTrue(ScriptRegistry.hasFailed(["AAAAAAAA"]));
      assert.deepStrictEqual(scriptPaths(), []);
      sinon.assert.calledTwice(defineB);
    });
  });

  describe("runtimeDigest()", () => {
    itReadsBundleDigest("runtimeDigest", "hologram/runtime.js");
  });

  describe("snapshotChunkDigests()", () => {
    const otherPageModule = Type.alias("Hologram.Test.Fixtures.OtherPage");

    const load = (digest, isSharedPageCode = false) => {
      PageCode.noteChunks([digest]);
      ScriptRegistry.statuses.set(digest, "loaded");

      if (isSharedPageCode) {
        ScriptRegistry.sharedPageCodeDigests.add(digest);
      }
    };

    it("lists the chunks the tab was told of that have loaded", () => {
      load("AAAAAAAA");
      PageCode.noteChunks(["BBBBBBBB", "CCCCCCCC"]);
      ScriptRegistry.statuses.set("BBBBBBBB", "requested");
      ScriptRegistry.statuses.set("DDDDDDDD", "loaded");

      assert.deepStrictEqual(PageCode.snapshotChunkDigests(pageModule), [
        "AAAAAAAA",
      ]);
    });

    it("keeps the shared code the page was mounted with and leaves out the rest", () => {
      load("AAAAAAAA", true);
      load("BBBBBBBB", true);
      load("CCCCCCCC", true);
      PageCode.noteMountedChunks(pageModule, ["AAAAAAAA", "BBBBBBBB"]);
      PageCode.noteMountedChunks(otherPageModule, ["BBBBBBBB", "CCCCCCCC"]);

      assert.deepStrictEqual(PageCode.snapshotChunkDigests(pageModule), [
        "AAAAAAAA",
        "BBBBBBBB",
      ]);

      assert.deepStrictEqual(PageCode.snapshotChunkDigests(otherPageModule), [
        "BBBBBBBB",
        "CCCCCCCC",
      ]);
    });

    it("keeps every chunk that isn't shared page code, whatever page it came with", () => {
      load("AAAAAAAA");
      load("BBBBBBBB");
      PageCode.noteMountedChunks(otherPageModule, ["BBBBBBBB"]);

      assert.deepStrictEqual(PageCode.snapshotChunkDigests(pageModule), [
        "AAAAAAAA",
        "BBBBBBBB",
      ]);
    });

    it("leaves out shared code for a page that was never mounted", () => {
      load("AAAAAAAA", true);

      assert.deepStrictEqual(PageCode.snapshotChunkDigests(pageModule), []);
    });

    it("leaves out shared code the page was mounted with that isn't loaded", () => {
      PageCode.requestChunks(["AAAAAAAA"]);
      PageCode.noteMountedChunks(pageModule, ["AAAAAAAA"]);

      try {
        assert.deepStrictEqual(PageCode.snapshotChunkDigests(pageModule), []);
      } finally {
        document.head
          .querySelector('script[src="/hologram/chunk-AAAAAAAA.js"]')
          .remove();
      }
    });
  });
});
