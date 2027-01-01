/* eslint-disable hologram/no-term-field-access -- the messages, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "../support/helpers.mjs";

import AssetPathRegistry from "../../../assets/js/asset_path_registry.mjs";
import Client from "../../../assets/js/client.mjs";
import DataLayer from "../../../assets/js/data_layer.mjs";
import Deserializer from "../../../assets/js/deserializer.mjs";
import {defineStructFunctions} from "../../../assets/js/elixir/hologram/entity.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Model from "../../../assets/js/model.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import OsEnv from "../../../assets/js/erts/os_env.mjs";
import PortedFunctions from "../../../assets/js/ported_functions.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import SharedState from "../../../assets/js/erts/shared_state.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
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

  const scriptA = {
    digest: "AAAAAAAA",
    outdatedAt: null,
    path: "/hologram/page-A-AAAAAAAA.js",
  };

  const scriptB = {
    digest: "BBBBBBBB",
    outdatedAt: null,
    path: "/hologram/chunk-BBBBBBBB.js",
  };

  const scriptC = {
    digest: "CCCCCCCC",
    outdatedAt: null,
    path: "/hologram/chunk-CCCCCCCC.js",
  };

  // Statics and globals that a start or a test sets, all of them shared with the other test files.
  const SAVED = [
    [AssetPathRegistry, ["entries", "manifest"]],
    [
      ERTS,
      [
        "clockFloor",
        "clockOffset",
        "keptTimeOffset",
        "lastNowMicroseconds",
        "localTermHashSeed",
        "scheduler",
        "threads",
        "workerPool",
      ],
    ],
    [NodeTable, ["clientCreation"]],
    [ScriptRegistry, ["defineFunctions", "paths", "statuses"]],
    [TrustedTypes, ["cachedPolicy"]],
    [Threads, ["handlers"]],
    [WorkerRuntime, ["dataLayer", "failureReason"]],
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

  // Hands the body over as when it comes from the page's channel.
  const handle = (body) => Threads.handlers[body.type](body, 0);
  const applyEntry = (fields) => handle({type: "entry", ...fields});

  const startMessage = (fields = {}) => ({
    type: "start",
    assetManifest: assetManifest,
    clientCreation: 123,
    clockOrigin: Date.now() - performance.now() - 1_000,
    localTermHashSeed: 456,
    maxSize: 6,
    scripts: [],
    sharedState: {atoms: [], changes: [], rules: []},
    slot: 2,
    threads: {
      clock: 7,
      entryCounts: new Map([[0, 3]]),
      slotStates: new Map([[1, "ready"]]),
      spawnCounts: new Map(),
    },
    timeOffset: 789n,
    ...fields,
  });

  const start = (fields = {}) => send(startMessage(fields));

  const connect = (ports, times = {now: 0, pageNow: 0}) =>
    send({type: "connect", ports: ports, times: times});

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
      [scriptC.path]: announcing("c"),
    };

    ScriptRegistry.defineFunctions = new Map();
    ScriptRegistry.paths = new Map();
    ScriptRegistry.statuses = new Map();
    TrustedTypes.cachedPolicy = null;
    WorkerRuntime.failureReason = null;

    Scheduler.reset();
    Threads.reset();
    Threads.handlers = {};
    ERTS.scheduler = Scheduler;
    ERTS.threads = Threads;
    ERTS.workerPool = {maxSize: 1};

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

    WorkerRuntime.run(null);
    globalThis.addEventListener.resetHistory();
  });

  afterEach(() => {
    sinon.restore();
    SharedState.reset();
    OsEnv.clear();
    Scheduler.reset();
    Threads.reset();
    restoreSaved();
  });

  // Records when the copies of each script are held and let go, among the other events.
  const recordCopyChanges = () => {
    sinon
      .stub(Interpreter, "holdScriptCopies")
      .callsFake((digest) => events.push(`hold ${digest}`));

    sinon
      .stub(Interpreter, "releaseScriptCopies")
      .callsFake((digest) => events.push(`release ${digest}`));
  };

  const assertFailed = (reason, digests) =>
    assert.deepStrictEqual(posted().at(-1), {
      type: "failed",
      digests: digests,
      reason: reason,
    });

  describe("run()", () => {
    it("listens for messages, and for nothing else", () => {
      const documentSpy = sinon.spy(document, "addEventListener");
      const windowSpy = sinon.spy(window, "addEventListener");
      const connectStub = sinon.stub(Client, "connect");

      WorkerRuntime.run(null);

      const [[type, listener]] = globalThis.addEventListener.args;
      assert.equal(type, "message");

      listener({data: startMessage({scripts: [scriptA]})});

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
        maxSize: ERTS.workerPool.maxSize,
        ownSlot: Threads.ownSlot,
        slotStates: Threads.slotStates,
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

      sinon.stub(Date, "now").returns(50_000);
      sinon.stub(performance, "now").returns(200);

      start({clockOrigin: 40_000, scripts: [scriptA]});

      const expected = {
        assetManifest: assetManifest,
        clientCreation: 123,
        clockOffset: 9_800,
        keptTimeOffset: 789n,
        localTermHashSeed: 456,
        maxSize: 6,
        ownSlot: 2,
        slotStates: new Map([[1, "ready"]]),
      };

      // The data model and the script each at their import and definition, and the ported functions.
      assert.deepStrictEqual(seen, Array(5).fill(expected));
    });

    it("takes over the shared state before the scripts are defined", () => {
      const change = {key: "NAME", value: "a", clock: 1, slot: 0};
      let seen;

      scriptBodies[scriptA.path] = () =>
        announce(() => {
          seen = [
            OsEnv.get("NAME"),
            Type.existingAtom("worker_runtime_test_snapshot_atom") !== null,
          ];
        });

      start({
        scripts: [scriptA],
        sharedState: {
          atoms: ["worker_runtime_test_snapshot_atom"],
          changes: [["env", change]],
          rules: [],
        },
      });

      assert.deepStrictEqual(seen, ["a", true]);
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
      assertFailed("Error: my_error", ["AAAAAAAA"]);
    });

    it("fails when the data model bundle left nothing behind", () => {
      delete globalThis.Hologram.sync;
      scriptBodies[DATA_MODEL_PATH] = () => {};

      start({scripts: [scriptA]});

      assert.lengthOf(posted(), 1);
      assertFailed(
        "HologramRuntimeError: Failed to load the data model bundle",
        [],
      );
    });

    it("fails when a definition raises", () => {
      scriptBodies[scriptA.path] = () =>
        announce(() => {
          throw new Error("my_error");
        });

      start({scripts: [scriptA, scriptB]});

      assert.lengthOf(posted(), 1);
      assertFailed("Error: my_error", ["AAAAAAAA", "BBBBBBBB"]);
    });

    it("fails with what an Elixir error says about itself", () => {
      scriptBodies[scriptA.path] = () =>
        announce(() => {
          throw new HologramBoxedError(
            Type.errorStruct("ArgumentError", "my_message"),
          );
        });

      start({scripts: [scriptA]});

      assertFailed("** (ArgumentError) my_message", ["AAAAAAAA"]);
    });

    it("fails with a fixed reason when an Elixir error's text can't be worked out", () => {
      const error = new HologramBoxedError(Type.atom("a"));

      sinon.stub(error, "text").get(() => {
        throw new HologramBoxedError(Type.atom("b"));
      });

      scriptBodies[scriptA.path] = () =>
        announce(() => {
          throw error;
        });

      start({scripts: [scriptA]});

      assertFailed("an Elixir error whose message can't be worked out", [
        "AAAAAAAA",
      ]);
    });

    it("fails with a thrown value that can't be turned into a string", () => {
      scriptBodies[scriptA.path] = () => {
        throw Object.create(null);
      };

      start({scripts: [scriptA]});

      assert.lengthOf(posted(), 1);
      assertFailed("throw: unprintable JavaScript value", ["AAAAAAAA"]);
    });

    it("fails, defining nothing, when a script doesn't announce itself", () => {
      scriptBodies[scriptA.path] = () => {};

      start({scripts: [scriptA, scriptB]});

      assert.lengthOf(posted(), 1);
      assertFailed(
        `HologramRuntimeError: Failed to run script: 1 of 2 announced themselves: ${scriptA.path}, ${scriptB.path}`,
        ["AAAAAAAA", "BBBBBBBB"],
      );

      assert.notInclude(events, "define b BBBBBBBB");
    });

    describe("with outdated scripts", () => {
      const scriptD = {
        digest: "DDDDDDDD",
        outdatedAt: null,
        path: "/hologram/chunk-DDDDDDDD.js",
      };

      const scriptE = {
        digest: "EEEEEEEE",
        outdatedAt: null,
        path: "/hologram/chunk-EEEEEEEE.js",
      };

      beforeEach(() => {
        recordCopyChanges();
        scriptBodies[scriptD.path] = announcing("d");
        scriptBodies[scriptE.path] = announcing("e");
      });

      it("imports them one at a time and lets go of the copies of each move's before the next, then the current ones together", () => {
        start({
          scripts: [
            {...scriptA, outdatedAt: 1},
            {...scriptB, outdatedAt: 1},
            {...scriptC, outdatedAt: 2},
            scriptD,
            scriptE,
          ],
        });

        assert.deepStrictEqual(events, [
          "define ported functions",
          `import ${scriptA.path}`,
          "define a AAAAAAAA",
          `import ${scriptB.path}`,
          "define b BBBBBBBB",
          "release AAAAAAAA",
          "release BBBBBBBB",
          `import ${scriptC.path}`,
          "define c CCCCCCCC",
          "release CCCCCCCC",
          `import ${scriptD.path} ${scriptE.path}`,
          "define d DDDDDDDD",
          "define e EEEEEEEE",
          "post ready",
        ]);
      });

      // B was outdated already when the page defined it, and A and C were outdated by a later move.
      it("holds the copies of one that was outdated only after the next was defined", () => {
        start({
          scripts: [
            {...scriptA, outdatedAt: 3},
            {...scriptB, outdatedAt: 2},
            {...scriptC, outdatedAt: 3},
          ],
        });

        assert.deepStrictEqual(events, [
          "define ported functions",
          `import ${scriptA.path}`,
          "define a AAAAAAAA",
          `import ${scriptB.path}`,
          "define b BBBBBBBB",
          "release BBBBBBBB",
          `import ${scriptC.path}`,
          "define c CCCCCCCC",
          "release AAAAAAAA",
          "release CCCCCCCC",
          "post ready",
        ]);
      });

      it("goes on without one that can't be imported or whose definitions raise", () => {
        // Its leftovers mustn't be defined with the next script.
        scriptBodies[scriptA.path] = () => {
          announcing("a")();
          throw new Error("my_error");
        };

        scriptBodies[scriptB.path] = () =>
          announce(() => {
            throw new Error("my_error");
          });

        start({
          scripts: [
            {...scriptA, outdatedAt: 1},
            {...scriptB, outdatedAt: 1},
            {...scriptC, outdatedAt: 1},
            scriptD,
          ],
        });

        assert.deepStrictEqual(
          events.filter((event) => event.startsWith("define ")),
          ["define ported functions", "define c CCCCCCCC", "define d DDDDDDDD"],
        );

        assert.deepStrictEqual(posted(), [{type: "ready"}]);
        assert.isNull(WorkerRuntime.failureReason);
      });

      it("fails when a current one after them can't be loaded", () => {
        scriptBodies[scriptB.path] = () => {
          throw new Error("my_error");
        };

        start({scripts: [{...scriptA, outdatedAt: 1}, scriptB]});

        assert.lengthOf(posted(), 1);
        assertFailed("Error: my_error", ["BBBBBBBB"]);
      });
    });

    // With the real copies, whose digests stay released for the other tests.
    it("doesn't keep a copy of an earlier build in place of a later build's function", () => {
      const oldScript = {
        digest: "worker_runtime_old_digest",
        outdatedAt: 1,
        path: "/hologram/chunk-old.js",
      };

      const newScript = {
        digest: "worker_runtime_new_digest",
        outdatedAt: 2,
        path: "/hologram/chunk-new.js",
      };

      const definePlain = (result) =>
        Interpreter.defineErlangFunction(
          "worker_runtime_start_test",
          "my_fun",
          0,
          () => Type.atom(result),
        );

      scriptBodies[oldScript.path] = () =>
        announce(() => {
          definePlain("old");

          Interpreter.defineErlangFunctionCopy(
            "worker_runtime_start_test",
            "my_fun",
            0,
            () => Type.atom("old copy"),
          );
        });

      scriptBodies[newScript.path] = () => announce(() => definePlain("new"));

      try {
        start({scripts: [oldScript, newScript]});

        const proxy = globalThis.Erlang_Worker_Runtime_Start_Test;

        assert.deepStrictEqual(proxy["my_fun/0"](), Type.atom("new"));
        assert.isFalse("my_fun@async/0" in proxy);
      } finally {
        delete globalThis.Erlang_Worker_Runtime_Start_Test;
      }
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
      applyEntry({kind: "load", script: scriptB});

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

      applyEntry({kind: "load", script: scriptB});

      sinon.assert.calledOnceWithExactly(createScriptURL, scriptB.path);
      assert.strictEqual(globalThis.importScripts.args[0][0], trustedUrl);
    });

    it("fails when the script can't be imported", () => {
      scriptBodies[scriptB.path] = () => {
        throw new Error("my_error");
      };

      applyEntry({kind: "load", script: scriptB});

      assertFailed("Error: my_error", ["BBBBBBBB"]);
    });

    it("fails when the definition raises", () => {
      scriptBodies[scriptB.path] = () =>
        announce(() => {
          throw new Error("my_error");
        });

      applyEntry({kind: "load", script: scriptB});

      assertFailed("Error: my_error", ["BBBBBBBB"]);
    });

    it("fails when the script doesn't announce itself", () => {
      scriptBodies[scriptB.path] = () => {};

      applyEntry({kind: "load", script: scriptB});

      assertFailed(
        `HologramRuntimeError: Failed to run script: 0 of 1 announced themselves: ${scriptB.path}`,
        ["BBBBBBBB"],
      );
    });

    it("goes on after a failure, also when the failed script had announced itself", () => {
      scriptBodies[scriptB.path] = () => {
        announcing("b")();
        throw new Error("my_error");
      };

      applyEntry({kind: "load", script: scriptB});
      applyEntry({kind: "load", script: scriptC});

      assert.deepStrictEqual(events, [
        `import ${scriptB.path}`,
        "post failed",
        `import ${scriptC.path}`,
        "define c CCCCCCCC",
      ]);
    });
  });

  describe("load of a script the worker may have already", () => {
    beforeEach(() => {
      start({scripts: [scriptA]});
      recordCopyChanges();
      events = [];
      globalThis.postMessage.resetHistory();
    });

    it("defines it again without an import, with its copies held", () => {
      applyEntry({kind: "load", script: scriptA});

      assert.deepStrictEqual(events, ["hold AAAAAAAA", "define a AAAAAAAA"]);
      assert.isTrue(ScriptRegistry.isLoaded(["AAAAAAAA"]));
    });

    it("imports one the worker doesn't have, with its copies held", () => {
      applyEntry({kind: "load", script: scriptB});

      assert.deepStrictEqual(events, [
        "hold BBBBBBBB",
        `import ${scriptB.path}`,
        "define b BBBBBBBB",
      ]);
    });

    it("imports one that was forgotten", () => {
      applyEntry({kind: "forget", digests: ["AAAAAAAA"]});
      applyEntry({kind: "load", script: scriptA});

      assert.deepStrictEqual(events, [
        "hold AAAAAAAA",
        `import ${scriptA.path}`,
        "define a AAAAAAAA",
      ]);
    });

    it("lets go of the copies of one that is outdated already before it defines it", () => {
      applyEntry({kind: "load", script: {...scriptA, outdatedAt: 1}});
      applyEntry({kind: "load", script: {...scriptB, outdatedAt: 2}});

      assert.deepStrictEqual(events, [
        "release AAAAAAAA",
        "define a AAAAAAAA",
        "release BBBBBBBB",
        `import ${scriptB.path}`,
        "define b BBBBBBBB",
      ]);
    });

    it("goes on without an outdated one that can't be imported", () => {
      scriptBodies[scriptB.path] = () => {
        throw new Error("my_error");
      };

      applyEntry({kind: "load", script: {...scriptB, outdatedAt: 1}});

      assert.deepStrictEqual(posted(), []);
      assert.isNull(WorkerRuntime.failureReason);
    });

    it("fails when the definitions raise this time, and imports it the next time", async () => {
      const define = sinon.stub();
      define.onSecondCall().throws(new Error("my_error"));
      scriptBodies[scriptB.path] = () => announce(define);

      applyEntry({kind: "load", script: scriptB});
      applyEntry({kind: "load", script: scriptB});

      assert.lengthOf(posted(), 1);
      assertFailed("Error: my_error", ["BBBBBBBB"]);

      // Nothing else is raised later, outside the entry.
      await waitForEventLoop();

      events = [];
      applyEntry({kind: "load", script: scriptB});
      assert.include(events, `import ${scriptB.path}`);
    });

    it("doesn't define what a failed import left behind", () => {
      scriptBodies[scriptB.path] = () => {
        announcing("b")();
        throw new Error("my_error");
      };

      applyEntry({kind: "load", script: scriptB});
      applyEntry({kind: "load", script: scriptA});

      assert.deepStrictEqual(events.slice(-2), [
        "hold AAAAAAAA",
        "define a AAAAAAAA",
      ]);

      assert.notInclude(events, "define b BBBBBBBB");
    });
  });

  describe("call", () => {
    const module = Type.atom("worker_runtime_test");
    const a = Type.atom("a");
    const b = Type.atom("b");

    // The processes that pausing/1 has paused, oldest first.
    let paused;

    const define = (name, arity, jsFunction) =>
      Interpreter.defineErlangFunction(
        "worker_runtime_test",
        name,
        arity,
        jsFunction,
      );

    const raising = (error) => () => {
      throw error();
    };

    const call = (id, name, args = []) =>
      handle({
        type: "call",
        id: id,
        call: Serializer.serialize(
          Type.tuple([module, Type.atom(name), Type.list(args)]),
          "client",
        ),
      });

    // Lets the paused process go on, with the value as what it was waiting for.
    const resume = (process, value) => Scheduler.resume(process, [value]);

    const assertAnswer = (expected) =>
      assert.deepStrictEqual(posted(), [expected]);

    const assertRaised = (kind, value) => {
      assert.lengthOf(posted(), 1);
      const [{type, id, error}] = posted();

      assert.equal(type, "raised");
      assert.equal(id, 1);

      assert.deepStrictEqual(
        Deserializer.deserialize(error),
        Type.tuple([Type.atom(kind), value]),
      );
    };

    beforeEach(() => {
      paused = [];

      define("pair", 2, (left, right) => Type.tuple([left, right]));

      // Returns its argument and the value it's resumed with.
      Interpreter.definePausableFunction(
        "worker_runtime_test",
        "pausing",
        1,
        (stack) => {
          stack.push(Scheduler.state.x[0], (stack) => {
            const arg = stack.pop();
            Scheduler.state.x[0] = Type.tuple([arg, Scheduler.state.x[0]]);
            return stack.pop();
          });

          paused.push(Scheduler.current());
          return Scheduler.pause(stack.pop());
        },
      );
    });

    afterEach(() => {
      delete globalThis.Erlang_Worker_Runtime_Test;
    });

    it("answers with the result", async () => {
      call(1, "pair", [a, b]);
      await waitForEventLoop();

      assertAnswer({
        type: "result",
        id: 1,
        result: Serializer.serialize(Type.tuple([a, b]), "client"),
      });
    });

    it("answers a function that pauses once it returns", async () => {
      call(1, "pausing", [a]);
      await waitForEventLoop();

      assert.deepStrictEqual(posted(), []);

      resume(paused[0], b);
      await waitForEventLoop();

      assertAnswer({
        type: "result",
        id: 1,
        result: Serializer.serialize(Type.tuple([a, b]), "client"),
      });
    });

    it("answers a function that fails after a pause", async () => {
      Interpreter.definePausableFunction(
        "worker_runtime_test",
        "exiting",
        0,
        () => {
          paused.push(Scheduler.current());

          return Scheduler.pause(() => {
            throw new HologramBoxedError(a, Type.atom("exit"));
          });
        },
      );

      call(1, "exiting");
      await waitForEventLoop();
      assert.deepStrictEqual(posted(), []);

      resume(paused[0], b);
      await waitForEventLoop();

      assertRaised("exit", a);
    });

    it("runs other calls while one is paused", async () => {
      call(1, "pausing", [a]);
      call(2, "pausing", [b]);
      call(3, "pair", [a, b]);
      await waitForEventLoop();

      resume(paused[1], a);
      await waitForEventLoop();

      resume(paused[0], a);
      await waitForEventLoop();

      assert.deepStrictEqual(
        posted().map(({id}) => id),
        [3, 2, 1],
      );
    });

    it("answers a raise with the exception", async () => {
      const struct = Type.errorStruct("ArgumentError", "my_message");

      define(
        "raising",
        0,
        raising(() => new HologramBoxedError(struct)),
      );

      call(1, "raising");
      await waitForEventLoop();

      assertRaised("error", struct);
    });

    // The value is a reference to an object of the worker, so only the texts can be read on the page.
    it("answers a rejected promise with a Hologram.JSError that has its name and message", async () => {
      Interpreter.definePausableFunction(
        "worker_runtime_test",
        "awaiting",
        0,
        (stack) =>
          Scheduler.awaitPromise(
            Promise.reject(new TypeError("my_message")),
            stack.pop(),
          ),
      );

      call(1, "awaiting");
      await waitForEventLoop();

      assert.lengthOf(posted(), 1);
      assert.equal(posted()[0].type, "raised");

      const [kind, struct] = Type.tupleToArray(
        Deserializer.deserialize(posted()[0].error),
      );

      const field = (name) => Type.mapGet(struct, Type.atom(name));

      assert.deepStrictEqual(kind, Type.atom("error"));
      assert.isTrue(Type.isStruct(struct, "Hologram.JSError"));
      assert.deepStrictEqual(field("name"), Type.bitstring("TypeError"));
      assert.deepStrictEqual(field("message"), Type.bitstring("my_message"));
      assert.isTrue(Type.isNativeValueStruct(field("value")));
    });

    for (const kind of ["throw", "exit"]) {
      it(`answers a call that ends with a value of kind ${kind}`, async () => {
        define(
          "raising",
          0,
          raising(() => new HologramBoxedError(a, Type.atom(kind))),
        );

        call(1, "raising");
        await waitForEventLoop();

        assertRaised(kind, a);
      });
    }

    it("tells which function is missing", async () => {
      call(1, "missing", [a, b]);
      await waitForEventLoop();

      assert.lengthOf(posted(), 1);

      const [kind, struct] = Type.tupleToArray(
        Deserializer.deserialize(posted()[0].error),
      );

      const field = (name) => Type.mapGet(struct, Type.atom(name));

      assert.deepStrictEqual(kind, Type.atom("error"));
      assert.isTrue(Type.isStruct(struct, "UndefinedFunctionError"));
      assert.deepStrictEqual(field("module"), module);
      assert.deepStrictEqual(field("function"), Type.atom("missing"));
      assert.deepStrictEqual(field("arity"), Type.integer(2));
    });

    it("answers a JS error with its name and message", async () => {
      define(
        "raising",
        0,
        raising(() => new TypeError("my_message")),
      );

      call(1, "raising");
      await waitForEventLoop();

      assertAnswer({
        type: "errored",
        id: 1,
        name: "TypeError",
        message: "my_message",
      });
    });

    it("answers a result that can't be serialized", async () => {
      define("unserializable", 0, () => Type.tuple([Symbol("my_symbol")]));

      call(1, "unserializable");
      await waitForEventLoop();

      assertAnswer({
        type: "errored",
        id: 1,
        name: "HologramRuntimeError",
        message: 'type "symbol" is not supported by the serializer',
      });
    });

    it("answers a thrown value that can't be serialized", async () => {
      define(
        "raising",
        0,
        raising(
          () =>
            new HologramBoxedError(
              Type.tuple([Symbol("my_symbol")]),
              Type.atom("throw"),
            ),
        ),
      );

      call(1, "raising");
      await waitForEventLoop();

      assert.lengthOf(posted(), 1);
      assert.equal(posted()[0].type, "errored");
      assert.equal(posted()[0].id, 1);
    });

    it("answers a raise whose exception can't be worked out", async () => {
      const error = new HologramBoxedError(a);

      sinon.stub(error, "struct").get(() => {
        throw new TypeError("my_message");
      });

      define(
        "raising",
        0,
        raising(() => error),
      );

      call(1, "raising");
      await waitForEventLoop();

      assertAnswer({
        type: "errored",
        id: 1,
        name: "TypeError",
        message: "my_message",
      });
    });

    it("answers a call that can't be read", async () => {
      handle({type: "call", id: 1, call: "["});
      await waitForEventLoop();

      assert.lengthOf(posted(), 1);
      assert.equal(posted()[0].type, "errored");
      assert.equal(posted()[0].name, "SyntaxError");
    });

    it("finds a function of a script loaded just before", async () => {
      scriptBodies[scriptB.path] = () =>
        announce(() => define("loaded", 0, () => a));

      applyEntry({kind: "load", script: scriptB});
      call(1, "loaded");
      await waitForEventLoop();

      assertAnswer({
        type: "result",
        id: 1,
        result: Serializer.serialize(a, "client"),
      });
    });

    it("after a failure, answers the started calls and runs no new one", async () => {
      const late = sinon.spy(() => a);
      define("late", 0, late);

      scriptBodies[scriptB.path] = () => {
        throw new Error("my_error");
      };

      call(1, "pausing", [a]);
      applyEntry({kind: "load", script: scriptB});
      call(2, "late");
      await waitForEventLoop();

      assert.deepStrictEqual(posted(), [
        {type: "failed", digests: ["BBBBBBBB"], reason: "Error: my_error"},
        {type: "lost", id: 2, reason: "Error: my_error"},
      ]);

      globalThis.postMessage.resetHistory();
      resume(paused[0], b);
      await waitForEventLoop();

      assertAnswer({
        type: "result",
        id: 1,
        result: Serializer.serialize(Type.tuple([a, b]), "client"),
      });

      sinon.assert.notCalled(late);
    });
  });

  describe("connect", () => {
    it("uses the ports as the worker's own, with what is queued on them", async () => {
      const {port1, port2} = new MessageChannel();

      port2.postMessage({
        body: {
          type: "entry",
          kind: "slot",
          origin: 0,
          number: 4,
          slot: 3,
          state: "starting",
        },
        clock: 0,
        knows: {entries: [], spawns: []},
        now: 0,
      });

      start();
      connect([[0, port1]]);

      while (!Threads.slotStates.has(3)) {
        await waitForEventLoop();
      }

      const received = new Promise((resolve) => {
        port2.onmessage = ({data}) => resolve(data);
      });

      Threads.post(0, {type: "start", slot: 1});

      assert.deepStrictEqual((await received).body, {type: "start", slot: 1});
    });

    it("puts right a clock offset that a change of the OS clock made wrong while the worker loaded", async () => {
      const {port1, port2} = new MessageChannel();
      const received = new Promise((resolve) => {
        port2.onmessage = ({data}) => resolve(data);
      });

      const dateNow = sinon.stub(Date, "now");
      sinon.stub(performance, "now").returns(200);

      // The page posted start at 50 s, and the OS clock moved an hour ahead before the worker read it.
      dateNow.returns(50_000 + 3_600_000);
      start({clockOrigin: 40_000});
      assert.equal(ERTS.clockOffset, 3_609_800);

      connect([[0, port1]], {now: 10_000, pageNow: 10_000});
      assert.equal(ERTS.clockOffset, 9_800);

      Threads.post(0, {type: "start", slot: 1});
      assert.equal((await received).now, 10_000);

      port2.close();
    });

    it("leaves the worker behind, not ahead, when the OS clock changes before the message is read", () => {
      const dateNow = sinon.stub(Date, "now").returns(50_000);
      const now = sinon.stub(performance, "now").returns(200);
      start({clockOrigin: 40_000});

      // The page posts the message at 10 s of its time. The worker reads it 5 ms later, and the OS clock
      // has moved an hour ahead in between.
      dateNow.returns(50_005 + 3_600_000);
      now.returns(205);
      connect([], {now: 10_000, pageNow: 10_000});

      assert.equal(ERTS.monotonicTime(), 10_000);
    });

    it("leaves the worker behind, not ahead, after a pause between reading the clocks at the start", () => {
      // Each reading takes 10 ms.
      let elapsed = 0;
      sinon.stub(Date, "now").callsFake(() => 50_000 + (elapsed += 10));
      sinon.stub(performance, "now").callsFake(() => 200 + (elapsed += 10));

      start({clockOrigin: 40_000});
      assert.equal(ERTS.clockOffset, 9_790);
    });

    it("takes over the page's times, but not into the clock what other threads had sent to the page", () => {
      sinon.stub(performance, "now").returns(200);
      ERTS.lastNowMicroseconds = 0n;

      start();
      connect([], {lastNow: 500n, now: 10_000.5, pageNow: 10_000});

      assert.equal(ERTS.clockOffset, 9_800);
      assert.equal(ERTS.monotonicTime(), 10_000.5);
      assert.equal(ERTS.lastNowMicroseconds, 500n);
    });

    it("starts to share the worker's own changes, but not its code's atoms", async () => {
      scriptBodies[scriptA.path] = () =>
        announce(() => Type.atom("worker_runtime_test_script_atom"));

      const {port1, port2} = new MessageChannel();
      const received = [];
      port2.onmessage = ({data}) => received.push(data.body);

      start({
        scripts: [scriptA],
        threads: {
          clock: 0,
          entryCounts: new Map(),
          slotStates: new Map(),
          spawnCounts: new Map(),
        },
      });

      connect([[0, port1]]);
      OsEnv.put("NAME", "a");

      while (received.length === 0) {
        await waitForEventLoop();
      }

      assert.deepStrictEqual(
        received.map(({kind, key, origin}) => [kind, key, origin]),
        [["env", "NAME", 2]],
      );

      port2.close();
    });
  });

  it("release", () => {
    const releaseStub = sinon.stub(Interpreter, "releaseScriptCopies");

    applyEntry({kind: "release", digests: ["AAAAAAAA", "BBBBBBBB"]});

    assert.deepStrictEqual(releaseStub.args, [["AAAAAAAA"], ["BBBBBBBB"]]);
  });

  it("assets", () => {
    start();

    applyEntry({
      kind: "assets",
      assetManifest: {"my-static-path": "/my-new-path"},
    });

    assert.deepStrictEqual(
      AssetPathRegistry.lookup(Type.bitstring("my-static-path")),
      Type.bitstring("/my-new-path"),
    );
  });

  it("env, as one of the kinds of the shared state", () => {
    applyEntry({kind: "env", key: "NAME", value: "a", clock: 1, origin: 0});

    assert.equal(OsEnv.get("NAME"), "a");
  });

  describe("rules", () => {
    const DOC = "Hologram.Test.WorkerRuntimeDoc";
    const TAG = "Hologram.Test.WorkerRuntimeTag";

    const moduleNames = [DOC, TAG].map((type) =>
      Interpreter.moduleJsName(`Elixir.${type}`),
    );

    const entry = (fields = {}) => ({
      derived: {},
      inverses: {},
      operations: [],
      policy: {},
      ...fields,
    });

    const label = {definition: {value: "a"}, kind: "scalar", type: "string"};
    const policy = {read: [{predicates: [], to: null, via: null}]};

    // The second one leaves out the field that the first one adds.
    const frame1 = {
      policy_digest: "1",
      rules: {[DOC]: entry({derived: {label: label}})},
    };

    const frame2 = {
      policy_digest: "2",
      rules: {[DOC]: entry({policy: policy}), [TAG]: entry()},
    };

    beforeEach(() => {
      scriptBodies[DATA_MODEL_PATH] = () => {
        globalThis.Hologram.pendingDataModel = () => {
          globalThis.Hologram.sync = {
            model: {[DOC]: entry()},
            policyDigest: "0",
          };
        };
      };

      delete globalThis.Hologram.sync;

      // The rest of the data layer's functions would stay defined for the other test files.
      WorkerRuntime.dataLayer = {
        defineManuallyPortedFunctions: defineStructFunctions,
        enforceRules: DataLayer.enforceRules,
      };
    });

    afterEach(() => {
      moduleNames.forEach((name) => delete globalThis[name]);
      Model.reset();
    });

    const startWithRules = (rules) =>
      start({
        scripts: [scriptA],
        sharedState: {atoms: [], changes: [], rules: rules},
      });

    const assertBothApplied = () => {
      const {model, policyDigest} = globalThis.Hologram.sync;

      assert.equal(policyDigest, "2");
      assert.deepStrictEqual(model[DOC].derived, {label: label});
      assert.deepStrictEqual(model[DOC].policy, policy);
      assert.isTrue(globalThis[moduleNames[1]].__exports__.has("__struct__/0"));
    };

    it("in the snapshot are applied in order, before the scripts are defined", () => {
      let isDefined = false;

      scriptBodies[scriptA.path] = () =>
        announce(() => {
          assertBothApplied();
          isDefined = true;
        });

      startWithRules([frame1, frame2]);

      assert.deepStrictEqual(posted(), [{type: "ready"}]);
      assert.isTrue(isDefined);
    });

    it("in entries are applied on top of the ones in the snapshot", () => {
      startWithRules([frame1]);
      applyEntry({kind: "rules", frame: frame2});

      assertBothApplied();
    });
  });

  it("slot", () => {
    applyEntry({kind: "slot", slot: 1, state: "retired"});

    assert.deepStrictEqual(Threads.slotStates, new Map([[1, "retired"]]));
  });
});
