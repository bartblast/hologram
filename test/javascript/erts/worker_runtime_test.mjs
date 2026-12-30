/* eslint-disable hologram/no-term-field-access -- the messages, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "../support/helpers.mjs";

import AssetPathRegistry from "../../../assets/js/asset_path_registry.mjs";
import Client from "../../../assets/js/client.mjs";
import {defineStructFunctions} from "../../../assets/js/elixir/hologram/entity.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import PortedFunctions from "../../../assets/js/ported_functions.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import TrustedTypes from "../../../assets/js/trusted_types.mjs";
import Type from "../../../assets/js/type.mjs";
import WorkerRuntime from "../../../assets/js/erts/worker_runtime.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("WorkerRuntime", () => {
  const DATA_MODEL_PATH = "/hologram/data-model-DDDDDDDD.js";

  const assetManifest = {
    "hologram/data-model.js": DATA_MODEL_PATH,
    "my-static-path": "/my-asset-path",
  };

  const scriptA = {digest: "AAAAAAAA", path: "/hologram/page-A-AAAAAAAA.js"};
  const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

  // Statics and globals that a start or a test sets, all of them shared with the other test files.
  const SAVED = [
    [AssetPathRegistry, ["entries", "manifest"]],
    [ERTS, ["clockOffset", "keptTimeOffset", "localTermHashSeed"]],
    [NodeTable, ["clientCreation"]],
    [ScriptRegistry, ["paths", "statuses"]],
    [TrustedTypes, ["cachedPolicy"]],
    [WorkerRuntime, ["dataLayer", "hasFailed"]],
    [globalThis, ["addEventListener", "importScripts", "postMessage"]],
    [
      globalThis.Hologram,
      ["assetManifest", "pendingDataModel", "pendingScripts", "sync"],
    ],
  ];

  // What happened, in order: the imports, the definitions and the posted messages.
  let events, restoreSaved;

  // What each script does when it's imported, by its path.
  let scriptBodies;

  const announce = (define) => {
    globalThis.Hologram.pendingScripts ??= [];
    globalThis.Hologram.pendingScripts.push({
      define: define,
      digest: undefined,
    });
  };

  // A script that announces itself, and records its definition with the digest it's defined under.
  const announcing = (name) => () =>
    announce(() =>
      events.push(`define ${name} ${Interpreter.definingScriptDigest}`),
    );

  const posted = () =>
    globalThis.postMessage.getCalls().map((call) => call.args[0]);

  const send = (message) => WorkerRuntime.handleMessage({data: message});

  const start = (fields = {}) =>
    send({
      type: "start",
      assetManifest: assetManifest,
      clientCreation: 123,
      localTermHashSeed: 456,
      scripts: [],
      timeOffset: 789n,
      timeOrigin: performance.timeOrigin - 1_000,
      ...fields,
    });

  beforeEach(() => {
    const saved = SAVED.flatMap(([owner, names]) =>
      names.map((name) => [
        owner,
        name,
        Object.getOwnPropertyDescriptor(owner, name),
      ]),
    );

    restoreSaved = () =>
      saved.forEach(([owner, name, descriptor]) => {
        if (descriptor === undefined) {
          delete owner[name];
        } else {
          Object.defineProperty(owner, name, descriptor);
        }
      });

    events = [];

    scriptBodies = {
      [DATA_MODEL_PATH]: () => {
        globalThis.Hologram.pendingDataModel = () => {
          events.push("define data model");
          globalThis.Hologram.sync = {dataModelDigest: "DDDDDDDD"};
        };
      },
      [scriptA.path]: announcing("a"),
      [scriptB.path]: announcing("b"),
    };

    ScriptRegistry.paths = new Map();
    ScriptRegistry.statuses = new Map();
    TrustedTypes.cachedPolicy = null;
    WorkerRuntime.dataLayer = null;
    WorkerRuntime.hasFailed = false;

    delete globalThis.Hologram.pendingDataModel;
    delete globalThis.Hologram.pendingScripts;
    globalThis.Hologram.sync = null;

    globalThis.addEventListener = sinon.spy();

    globalThis.importScripts = sinon.spy((...paths) => {
      events.push(`import ${paths.join(" ")}`);
      paths.forEach((path) => scriptBodies[path]());
    });

    globalThis.postMessage = sinon.spy(({type}) => events.push(`post ${type}`));

    sinon
      .stub(PortedFunctions, "define")
      .callsFake(() => events.push("define ported functions"));
  });

  afterEach(() => {
    sinon.restore();
    restoreSaved();
  });

  const assertFailed = (reason) =>
    assert.deepStrictEqual(posted().at(-1), {
      type: "failed",
      reason: reason,
      startedCalls: [],
    });

  describe("run()", () => {
    it("listens for messages, and for nothing else", () => {
      const documentSpy = sinon.spy(document, "addEventListener");
      const windowSpy = sinon.spy(window, "addEventListener");
      const connectStub = sinon.stub(Client, "connect");

      WorkerRuntime.run(null);

      const [[type, listener]] = globalThis.addEventListener.args;
      assert.equal(type, "message");

      listener({
        data: {
          type: "start",
          assetManifest: assetManifest,
          clientCreation: 123,
          localTermHashSeed: 456,
          scripts: [scriptA],
          timeOffset: 789n,
          timeOrigin: performance.timeOrigin,
        },
      });

      assert.deepStrictEqual(posted(), [{type: "ready"}]);

      sinon.assert.calledOnce(globalThis.addEventListener);
      sinon.assert.notCalled(documentSpy);
      sinon.assert.notCalled(windowSpy);
      sinon.assert.notCalled(connectStub);
    });

    it("keeps the data layer", () => {
      const dataLayer = {};
      WorkerRuntime.run(dataLayer);

      assert.equal(WorkerRuntime.dataLayer, dataLayer);
    });
  });

  describe("start", () => {
    it("takes the page's values before anything is imported or defined", () => {
      const values = () => ({
        assetManifest: globalThis.Hologram.assetManifest,
        clientCreation: NodeTable.clientCreation,
        clockOffset: ERTS.clockOffset,
        keptTimeOffset: ERTS.keptTimeOffset,
        localTermHashSeed: ERTS.localTermHashSeed,
      });

      const seen = [];

      delete globalThis.Hologram.sync;

      scriptBodies[DATA_MODEL_PATH] = () => {
        seen.push(values());
        globalThis.Hologram.pendingDataModel = () => seen.push(values());
      };

      PortedFunctions.define.callsFake(() => seen.push(values()));
      scriptBodies[scriptA.path] = () => {
        seen.push(values());
        announce(() => seen.push(values()));
      };

      const timeOrigin = performance.timeOrigin - 1_000;
      start({scripts: [scriptA], timeOrigin: timeOrigin});

      const expected = {
        assetManifest: assetManifest,
        clientCreation: 123,
        clockOffset: performance.timeOrigin - timeOrigin,
        keptTimeOffset: 789n,
        localTermHashSeed: 456,
      };

      // The data model and the script each at their import and definition, and the ported functions.
      assert.deepStrictEqual(seen, Array(5).fill(expected));
    });

    it("defines the data model, then the functions, then the scripts, and is ready last", () => {
      delete globalThis.Hologram.sync;

      WorkerRuntime.dataLayer = {
        defineManuallyPortedFunctions: () =>
          events.push("define data layer functions"),
      };

      start({scripts: [scriptB, scriptA]});

      assert.deepStrictEqual(events, [
        `import ${DATA_MODEL_PATH}`,
        "define data model",
        "define ported functions",
        "define data layer functions",
        `import ${scriptB.path} ${scriptA.path}`,
        "define b BBBBBBBB",
        "define a AAAAAAAA",
        "post ready",
      ]);

      assert.deepStrictEqual(globalThis.Hologram.sync, {
        dataModelDigest: "DDDDDDDD",
      });

      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA", "BBBBBBBB"]));
      assert.deepStrictEqual(posted(), [{type: "ready"}]);
    });

    it("defines the struct functions of the model's entity types", () => {
      const moduleName = "Elixir_Hologram_Test_WorkerRuntimeEntity";

      scriptBodies[DATA_MODEL_PATH] = () => {
        globalThis.Hologram.pendingDataModel = () => {
          globalThis.Hologram.sync = {
            model: {"Hologram.Test.WorkerRuntimeEntity": {}},
          };
        };
      };

      delete globalThis.Hologram.sync;
      WorkerRuntime.dataLayer = {
        defineManuallyPortedFunctions: defineStructFunctions,
      };

      try {
        start();

        assert.deepStrictEqual(posted(), [{type: "ready"}]);

        const exports = globalThis[moduleName].__exports__;
        assert.isTrue(exports.has("__struct__/0"));
        assert.isTrue(exports.has("__struct__/1"));
      } finally {
        delete globalThis[moduleName];
      }
    });

    it("makes the asset paths available to the scripts", () => {
      let path = null;

      scriptBodies[scriptA.path] = () =>
        announce(() => {
          path = AssetPathRegistry.lookup(Type.bitstring("my-static-path"));
        });

      start({scripts: [scriptA]});

      assert.deepStrictEqual(path, Type.bitstring("/my-asset-path"));
    });

    it("doesn't import the data model when the runtime set the constants to null", () => {
      start({scripts: [scriptA]});

      assert.deepStrictEqual(globalThis.importScripts.args, [[scriptA.path]]);
      assert.isNull(globalThis.Hologram.sync);
    });

    it("imports nothing when there are no scripts and no data model", () => {
      start();

      sinon.assert.notCalled(globalThis.importScripts);
      assert.deepStrictEqual(posted(), [{type: "ready"}]);
    });

    it("imports through the Trusted Types policy", () => {
      delete globalThis.Hologram.sync;

      TrustedTypes.cachedPolicy = {
        createScriptURL: (url) => ({toString: () => `trusted:${url}`}),
      };

      const bodies = scriptBodies;

      scriptBodies = Object.fromEntries(
        Object.entries(bodies).map(([path, body]) => [`trusted:${path}`, body]),
      );

      start({scripts: [scriptA, scriptB]});

      assert.deepStrictEqual(
        globalThis.importScripts.args.map((paths) => paths.map(String)),
        [
          [`trusted:${DATA_MODEL_PATH}`],
          [`trusted:${scriptA.path}`, `trusted:${scriptB.path}`],
        ],
      );

      assert.deepStrictEqual(posted(), [{type: "ready"}]);
    });

    it("fails when a script can't be imported", () => {
      scriptBodies[scriptA.path] = () => {
        throw new Error("my_error");
      };

      start({scripts: [scriptA]});

      assert.lengthOf(posted(), 1);
      assertFailed("Error: my_error");
    });

    it("fails when the data model bundle left nothing behind", () => {
      delete globalThis.Hologram.sync;
      scriptBodies[DATA_MODEL_PATH] = () => {};

      start();

      assert.lengthOf(posted(), 1);
      assertFailed(
        "HologramRuntimeError: Failed to load the data model bundle",
      );
    });

    it("fails when a definition raises", () => {
      scriptBodies[scriptA.path] = () =>
        announce(() => {
          throw new Error("my_error");
        });

      start({scripts: [scriptA, scriptB]});

      assert.lengthOf(posted(), 1);
      assertFailed("Error: my_error");
    });

    it("fails, defining nothing, when a script doesn't announce itself", () => {
      scriptBodies[scriptA.path] = () => {};

      start({scripts: [scriptA, scriptB]});

      assert.lengthOf(posted(), 1);
      assertFailed(
        `HologramRuntimeError: Failed to run script: 1 of 2 announced themselves: ${scriptA.path}, ${scriptB.path}`,
      );

      assert.notInclude(events, "define b BBBBBBBB");
    });
  });

  describe("load", () => {
    beforeEach(() => {
      start({scripts: [scriptA]});
      events = [];
      globalThis.importScripts.resetHistory();
      globalThis.postMessage.resetHistory();
    });

    it("imports and defines the script, without an answer", () => {
      send({type: "load", script: scriptB});

      assert.deepStrictEqual(events, [
        `import ${scriptB.path}`,
        "define b BBBBBBBB",
      ]);

      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA", "BBBBBBBB"]));
    });

    it("imports through the Trusted Types policy", () => {
      const trustedUrl = {toString: () => scriptB.path};
      const createScriptURL = sinon.stub().returns(trustedUrl);

      TrustedTypes.cachedPolicy = {createScriptURL: createScriptURL};

      send({type: "load", script: scriptB});

      sinon.assert.calledOnceWithExactly(createScriptURL, scriptB.path);
      assert.strictEqual(globalThis.importScripts.args[0][0], trustedUrl);
    });

    it("fails when the script can't be imported", () => {
      scriptBodies[scriptB.path] = () => {
        throw new Error("my_error");
      };

      send({type: "load", script: scriptB});

      assertFailed("Error: my_error");
    });

    it("fails when the definition raises", () => {
      scriptBodies[scriptB.path] = () =>
        announce(() => {
          throw new Error("my_error");
        });

      send({type: "load", script: scriptB});

      assertFailed("Error: my_error");
    });

    it("fails when the script doesn't announce itself", () => {
      scriptBodies[scriptB.path] = () => {};

      send({type: "load", script: scriptB});

      assertFailed(
        `HologramRuntimeError: Failed to run script: 0 of 1 announced themselves: ${scriptB.path}`,
      );
    });
  });

  it("release", () => {
    const releaseStub = sinon.stub(Interpreter, "releaseScriptCopies");

    send({type: "release", digests: ["AAAAAAAA", "BBBBBBBB"]});

    assert.deepStrictEqual(releaseStub.args, [["AAAAAAAA"], ["BBBBBBBB"]]);
  });

  it("assets", () => {
    start();
    send({type: "assets", assetManifest: {"my-static-path": "/my-new-path"}});

    assert.deepStrictEqual(
      AssetPathRegistry.lookup(Type.bitstring("my-static-path")),
      Type.bitstring("/my-new-path"),
    );
  });

  it("ignores every message after a failure", () => {
    const releaseStub = sinon.stub(Interpreter, "releaseScriptCopies");

    scriptBodies[scriptA.path] = () => {
      throw new Error("my_error");
    };

    start({scripts: [scriptA]});

    const manifest = AssetPathRegistry.manifest;
    events = [];

    send({type: "load", script: scriptB});
    send({type: "release", digests: ["BBBBBBBB"]});
    send({type: "assets", assetManifest: {}});
    start();

    assert.deepStrictEqual(events, []);
    assert.strictEqual(AssetPathRegistry.manifest, manifest);
    sinon.assert.notCalled(releaseStub);
  });
});
