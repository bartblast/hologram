"use strict";

import {
  assert,
  assertRaisedLater,
  defineRuntimeGlobals,
  errorsRaisedLater,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import BootData from "../../assets/js/boot_data.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import InitialScripts from "../../assets/js/initial_scripts.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageCodeRetry from "../../assets/js/page_code_retry.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageFailureNotice from "../../assets/js/page_failure_notice.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("InitialScripts", () => {
  const fieldNames = [
    "assetManifest",
    "chunksDigest",
    "csrfToken",
    "identityTag",
    "initialChunkDigests",
    "initialPageDigest",
    "instanceId",
    "instanceToken",
    "replicaId",
    "replicaToken",
    "userSeal",
  ];

  let originalBootData,
    originalFailureHandler,
    originalFields,
    originalRequestedPageDigests;

  // The runtime sets the failure handler when the document starts, which runs once per process.
  beforeEach(() => {
    originalBootData = BootData.data;
    originalFailureHandler = ScriptRegistry.failureHandler;
    originalRequestedPageDigests = LiveReload.requestedPageDigests;

    originalFields = Object.fromEntries(
      fieldNames.map((name) => [name, globalThis.Hologram[name]]),
    );

    LiveReload.requestedPageDigests = new Map();

    ScriptRegistry.failureHandler = (digest, path, isFetchFailure) =>
      PageCode.handleScriptFailure(digest, path, isFetchFailure);
  });

  // A script a test marked requested keeps its path, which a later test marking the script failed
  // would report the failure with.
  afterEach(() => {
    BootData.data = originalBootData;
    LiveReload.requestedPageDigests = originalRequestedPageDigests;

    for (const name of fieldNames) {
      globalThis.Hologram[name] = originalFields[name];
    }

    PageCodeRetry.reset();
    ScriptRegistry.failureHandler = originalFailureHandler;
    ScriptRegistry.paths.clear();
  });

  describe("digests()", () => {
    it("names the page bundle first, then the chunks", () => {
      globalThis.Hologram.initialChunkDigests = ["CCCCCCCC", "DDDDDDDD"];
      globalThis.Hologram.initialPageDigest = "my_page_digest";

      assert.deepStrictEqual(InitialScripts.digests(), [
        "my_page_digest",
        "CCCCCCCC",
        "DDDDDDDD",
      ]);
    });

    it("names only the chunks in a document without a page digest", () => {
      globalThis.Hologram.initialChunkDigests = ["CCCCCCCC"];
      globalThis.Hologram.initialPageDigest = undefined;

      assert.deepStrictEqual(InitialScripts.digests(), ["CCCCCCCC"]);
    });

    it("is empty in a document that names no scripts", () => {
      globalThis.Hologram.initialChunkDigests = undefined;
      globalThis.Hologram.initialPageDigest = undefined;

      assert.deepStrictEqual(InitialScripts.digests(), []);
    });
  });

  describe("list()", () => {
    it("gives the page bundle first, then the chunks, each with its path", () => {
      BootData.data = {
        pageModule: JSON.parse(
          Serializer.serialize(Type.atom("Elixir.MyPage"), "server"),
        ),
      };

      globalThis.Hologram.initialChunkDigests = ["CCCCCCCC"];
      globalThis.Hologram.initialPageDigest = "my_page_digest";

      assert.deepStrictEqual(InitialScripts.list(), [
        {
          digest: "my_page_digest",
          path: "/hologram/page-MyPage-my_page_digest.js",
        },
        {digest: "CCCCCCCC", path: "/hologram/chunk-CCCCCCCC.js"},
      ]);
    });

    it("gives only the chunks in a document without a page digest", () => {
      BootData.data = null;
      globalThis.Hologram.initialChunkDigests = ["CCCCCCCC"];
      globalThis.Hologram.initialPageDigest = undefined;

      assert.deepStrictEqual(InitialScripts.list(), [
        {digest: "CCCCCCCC", path: "/hologram/chunk-CCCCCCCC.js"},
      ]);
    });

    it("is empty in a document that names no scripts", () => {
      BootData.data = null;
      globalThis.Hologram.initialChunkDigests = undefined;
      globalThis.Hologram.initialPageDigest = undefined;

      assert.deepStrictEqual(InitialScripts.list(), []);
    });
  });

  describe("remove()", () => {
    let scripts;

    const appendScript = (src) => {
      const script = document.createElement("script");
      script.setAttribute("src", src);
      document.body.appendChild(script);
      scripts.push(script);

      return script;
    };

    beforeEach(() => {
      scripts = [];

      globalThis.Hologram.assetManifest = {
        "hologram/data-model.js": "/hologram/data-model-BBBB.js",
        "hologram/runtime.js": "/hologram/runtime-AAAA.js",
      };

      globalThis.Hologram.initialChunkDigests = ["CCCCCCCC"];
      globalThis.Hologram.initialPageDigest = "my_page_digest";
    });

    afterEach(() => scripts.forEach((script) => script.remove()));

    it("takes out the document's own scripts", () => {
      appendScript("/hologram/runtime-AAAA.js");
      appendScript("/hologram/data-model-BBBB.js");
      appendScript("/hologram/chunk-CCCCCCCC.js");
      appendScript("/hologram/page-MyPage-my_page_digest.js");

      InitialScripts.remove();

      assert.isTrue(scripts.every((script) => !script.isConnected));
    });

    it("leaves a script the runtime requested and one of another tool", () => {
      appendScript("/hologram/chunk-DDDDDDDD.js");
      appendScript("/hologram/page-OtherPage-other_digest.js");
      appendScript("/assets/app.js");

      InitialScripts.remove();

      assert.isTrue(scripts.every((script) => script.isConnected));
    });
  });

  describe("track()", () => {
    const url = (path) => new URL(path, document.baseURI).href;

    const chunkUrl = url("/hologram/chunk-CCCCCCCC.js");
    const pageUrl = url("/hologram/page-MyPage-my_page_digest.js");

    let block,
      documentAddEventListenerStub,
      originalPendingScripts,
      showFailureNoticeStub,
      windowAddEventListenerStub;

    // The capture-phase listener the call adds to the target for the event.
    const listener = (addEventListenerStub, eventType) => {
      const call = addEventListenerStub
        .getCalls()
        .find((call) => call.args[0] === eventType);

      assert.isTrue(call.args[2]);

      return call.args[1];
    };

    // A load event doesn't reach the window, so it is listened for on the document.
    const loadListener = () => listener(documentAddEventListenerStub, "load");

    const errorListener = () => listener(windowAddEventListenerStub, "error");

    const scriptWithSrc = (src) => {
      const script = document.createElement("script");
      script.src = src;

      return script;
    };

    const statuses = () => Array.from(ScriptRegistry.statuses);

    beforeEach(() => {
      originalPendingScripts = globalThis.Hologram.pendingScripts;

      block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";

      block.textContent = JSON.stringify({
        assetManifest: {},
        chunks: ["CCCCCCCC"],
        pageDigest: "my_page_digest",
        pageModule: JSON.parse(
          Serializer.serialize(Type.atom("Elixir.MyPage"), "server"),
        ),
      });

      document.body.appendChild(block);
      BootData.read();

      ScriptRegistry.statuses.set("CCCCCCCC", "requested");
      ScriptRegistry.statuses.set("my_page_digest", "requested");

      documentAddEventListenerStub = sinon.stub(document, "addEventListener");
      showFailureNoticeStub = sinon.stub(PageFailureNotice, "show");
      windowAddEventListenerStub = sinon.stub(window, "addEventListener");
    });

    afterEach(() => {
      documentAddEventListenerStub.restore();
      showFailureNoticeStub.restore();
      windowAddEventListenerStub.restore();
      block.remove();

      // With no block left, a read holds no boot data, so none leaks into a later test.
      BootData.read();

      globalThis.Hologram.pendingScripts = originalPendingScripts;
      delete globalThis.Hologram._failedScripts;
      delete globalThis.Hologram._loadedScripts;
      PageEpochs.deadEpochs.clear();
      MountGate.require([]);
      MountGate.cancel();
      ScriptRegistry.statuses.clear();
    });

    // What the start does before it tracks the scripts (see Hologram.#loadInitialScripts).
    const requireInitialScripts = () => {
      ScriptRegistry.statuses.clear();

      ScriptRegistry.markRequested([
        {
          digest: "my_page_digest",
          path: "/hologram/page-MyPage-my_page_digest.js",
        },
        {digest: "CCCCCCCC", path: "/hologram/chunk-CCCCCCCC.js"},
      ]);

      MountGate.require(["my_page_digest", "CCCCCCCC"]);
    };

    const messages = (errors) =>
      errors.map((error) => [error.constructor, error.message]);

    const pageEpoch = () =>
      Math.max(PageEpochs.domEpoch, PageEpochs.registryEpoch);

    // Left in place, the shell's listeners would record every script loaded later, for good.
    it("removes the shell's listeners and what they recorded once it has replayed it", () => {
      const documentRemoveEventListenerStub = sinon.stub(
        document,
        "removeEventListener",
      );

      const windowRemoveEventListenerStub = sinon.stub(
        window,
        "removeEventListener",
      );

      const recordFailedScript = () => {};
      const recordLoadedScript = () => {};

      requireInitialScripts();

      globalThis.Hologram._failedScripts = [];
      globalThis.Hologram._loadedScripts = [];
      globalThis.Hologram._recordFailedScript = recordFailedScript;
      globalThis.Hologram._recordLoadedScript = recordLoadedScript;

      try {
        InitialScripts.track();

        sinon.assert.calledOnceWithExactly(
          windowRemoveEventListenerStub,
          "error",
          recordFailedScript,
          true,
        );

        sinon.assert.calledOnceWithExactly(
          documentRemoveEventListenerStub,
          "load",
          recordLoadedScript,
          true,
        );

        assert.notProperty(globalThis.Hologram, "_failedScripts");
        assert.notProperty(globalThis.Hologram, "_loadedScripts");
        assert.notProperty(globalThis.Hologram, "_recordFailedScript");
        assert.notProperty(globalThis.Hologram, "_recordLoadedScript");
      } finally {
        documentRemoveEventListenerStub.restore();
        windowRemoveEventListenerStub.restore();
        delete globalThis.Hologram._recordFailedScript;
        delete globalThis.Hologram._recordLoadedScript;
      }
    });

    // An empty or cut-off file, for one, which would otherwise leave a dead page and a clean
    // console.
    it("reports the document's own scripts that failed before it, records the page's epoch dead and tracks the rest", () => {
      requireInitialScripts();

      globalThis.Hologram._failedScripts = [pageUrl];
      globalThis.Hologram._loadedScripts = [chunkUrl];

      const errors = errorsRaisedLater(() => InitialScripts.track());

      assert.deepStrictEqual(messages(errors), [
        [
          HologramRuntimeError,
          "Failed to load script: /hologram/page-MyPage-my_page_digest.js",
        ],
        [
          HologramRuntimeError,
          "Failed to run script: /hologram/chunk-CCCCCCCC.js",
        ],
      ]);

      assert.deepStrictEqual(Array.from(PageEpochs.deadEpochs), [pageEpoch()]);
      assert.isFunction(errorListener());
      assert.isFunction(loadListener());
    });

    it("reports the document's own scripts that can't be fetched after it, and has them fetched again for the mount that waits for them", () => {
      requireInitialScripts();
      MountGate.mountWhenReady(() => null);

      InitialScripts.track();

      assertRaisedLater(
        () => errorListener()({target: scriptWithSrc(pageUrl)}),
        HologramRuntimeError,
        "Failed to load script: /hologram/page-MyPage-my_page_digest.js",
      );

      assert.isNotNull(MountGate.pendingMount);
      assert.equal(PageEpochs.deadEpochs.size, 0);
      assert.isTrue(PageCodeRetry.entries.has("my_page_digest"));
    });

    it("reports the document's own scripts that can't run after it, and ends the mount that waits for them", () => {
      requireInitialScripts();
      MountGate.mountWhenReady(() => null);

      InitialScripts.track();

      assertRaisedLater(
        () => loadListener()({target: scriptWithSrc(pageUrl)}),
        HologramRuntimeError,
        "Failed to run script: /hologram/page-MyPage-my_page_digest.js",
      );

      assert.isNull(MountGate.pendingMount);
      assert.deepStrictEqual(Array.from(PageEpochs.deadEpochs), [pageEpoch()]);
      assert.equal(PageCodeRetry.entries.size, 0);
    });

    // The document's own page bundle runs whether or not its first mount does, so a live reload
    // must know of it from the start.
    it("records the document's own page bundle for live reload before the first mount", () => {
      LiveReload.requestedPageDigests = new Map();

      try {
        InitialScripts.track();

        assert.deepStrictEqual(
          LiveReload.requestedPageDigests,
          new Map([["Elixir.MyPage", new Set(["my_page_digest"])]]),
        );
      } finally {
        LiveReload.requestedPageDigests = new Map();
      }
    });

    // Another tool can add a script with the same file under a query string of its own.
    it("keeps a document's own script loaded when a script with its path fails later", () => {
      requireInitialScripts();
      ScriptRegistry.statuses.set("CCCCCCCC", "loaded");

      InitialScripts.track();

      const errors = errorsRaisedLater(() =>
        errorListener()({target: scriptWithSrc(chunkUrl)}),
      );

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "loaded"],
      ]);
    });

    it("leaves a document's own script loading when a script with its path and a query string fails", () => {
      requireInitialScripts();

      InitialScripts.track();

      const errors = errorsRaisedLater(() =>
        errorListener()({target: scriptWithSrc(`${chunkUrl}?v=2`)}),
      );

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "requested"],
      ]);
    });

    it("leaves a document's own script loading when a script with its path and an empty query string fails", () => {
      requireInitialScripts();

      InitialScripts.track();

      const errors = errorsRaisedLater(() =>
        errorListener()({target: scriptWithSrc(`${chunkUrl}?`)}),
      );

      assert.deepStrictEqual(errors, []);

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "requested"],
      ]);
    });

    it("leaves a document's own script loading when the shell recorded a failed script with its path and a fragment", () => {
      requireInitialScripts();
      globalThis.Hologram._failedScripts = [`${chunkUrl}#v2`];

      InitialScripts.track();

      assert.deepStrictEqual(statuses(), [
        ["my_page_digest", "requested"],
        ["CCCCCCCC", "requested"],
      ]);
    });

    it("marks failed the document's own scripts that failed before it, from the URLs the shell recorded", () => {
      globalThis.Hologram._failedScripts = [chunkUrl, pageUrl];

      InitialScripts.track();

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("marks failed the document's own scripts served under a path of the app's own", () => {
      globalThis.Hologram._failedScripts = [
        url("/app/hologram/chunk-CCCCCCCC.js"),
      ];

      InitialScripts.track();

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("leaves the document's own scripts as they are when another tool's script whose file name ends with the same digest fails", () => {
      globalThis.Hologram._failedScripts = [url("/assets/widget-CCCCCCCC.js")];

      InitialScripts.track();

      const onError = errorListener();
      onError({target: scriptWithSrc(url("/assets/widget-CCCCCCCC.js"))});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("marks failed the document's own scripts that failed before it when a script whose src isn't a URL failed too", () => {
      globalThis.Hologram._failedScripts = ["http://[", chunkUrl];

      InitialScripts.track();

      errorListener()({
        target: {
          localName: "script",
          namespaceURI: "http://www.w3.org/1999/xhtml",
          src: "http://[",
        },
      });

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "requested"],
      ]);
    });

    // Safari before version 17.
    it("marks failed the document's own scripts that failed before it where the browser has no URL.canParse", () => {
      const canParse = URL.canParse;
      delete URL.canParse;

      try {
        globalThis.Hologram._failedScripts = [chunkUrl];

        InitialScripts.track();
      } finally {
        URL.canParse = canParse;
      }

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("marks failed the document's own scripts that fail after it", () => {
      InitialScripts.track();

      const onError = errorListener();
      onError({target: scriptWithSrc(chunkUrl)});
      onError({target: scriptWithSrc(pageUrl)});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("leaves the document's own scripts as they are when other scripts fail", () => {
      globalThis.Hologram._failedScripts = [
        url("/assets/app.js"),
        url("/hologram/chunk-DDDDDDDD.js"),
      ];

      InitialScripts.track();

      errorListener()({
        target: scriptWithSrc(url("/hologram/page-MyPage-other.js")),
      });

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("leaves the document's own scripts as they are when an element other than a script fails", () => {
      InitialScripts.track();

      const image = document.createElement("img");
      image.src = chunkUrl;

      errorListener()({target: image});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    it("leaves the document's own scripts as they are when an SVG script fails or loads", () => {
      InitialScripts.track();

      const svgScript = document.createElementNS(
        "http://www.w3.org/2000/svg",
        "script",
      );

      errorListener()({target: svgScript});
      loadListener()({target: svgScript});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });

    // A script that runs without announcing itself never defines anything, so nothing waiting for
    // it would ever be done.
    it("marks failed the document's own scripts that ran before it without announcing themselves, from the URLs the shell recorded", () => {
      globalThis.Hologram._loadedScripts = [chunkUrl, pageUrl];

      InitialScripts.track();

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("marks failed the document's own scripts that run after it without announcing themselves", () => {
      InitialScripts.track();

      const onLoad = loadListener();
      onLoad({target: scriptWithSrc(chunkUrl)});
      onLoad({target: scriptWithSrc(pageUrl)});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "failed"],
        ["my_page_digest", "failed"],
      ]);
    });

    it("leaves the document's own scripts that ran and announced themselves as they are", () => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "CCCCCCCC"},
      ];

      ScriptRegistry.statuses.set("my_page_digest", "loaded");
      globalThis.Hologram._loadedScripts = [chunkUrl];

      InitialScripts.track();

      loadListener()({target: scriptWithSrc(pageUrl)});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "loaded"],
      ]);
    });

    it("leaves the document's own scripts as they are when other scripts or other elements load", () => {
      globalThis.Hologram._loadedScripts = [url("/hologram/chunk-DDDDDDDD.js")];

      InitialScripts.track();

      const image = document.createElement("img");
      image.src = chunkUrl;

      const onLoad = loadListener();
      onLoad({target: scriptWithSrc(url("/assets/app.js"))});
      onLoad({target: image});

      assert.deepStrictEqual(statuses(), [
        ["CCCCCCCC", "requested"],
        ["my_page_digest", "requested"],
      ]);
    });
  });
});
