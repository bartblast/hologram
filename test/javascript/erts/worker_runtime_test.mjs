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
import Deserializer from "../../../assets/js/deserializer.mjs";
import {defineStructFunctions} from "../../../assets/js/elixir/hologram/entity.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import PortedFunctions from "../../../assets/js/ported_functions.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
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
    [ERTS, ["clockOffset", "keptTimeOffset", "localTermHashSeed", "scheduler"]],
    [NodeTable, ["clientCreation"]],
    [ScriptRegistry, ["paths", "statuses"]],
    [TrustedTypes, ["cachedPolicy"]],
    [WorkerRuntime, ["dataLayer", "hasFailed", "startedCalls"]],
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
      clockOrigin: Date.now() - performance.now() - 1_000,
      localTermHashSeed: 456,
      scripts: [],
      timeOffset: 789n,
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
    WorkerRuntime.startedCalls = new Set();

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

  const assertFailed = (reason, digests) =>
    assert.deepStrictEqual(posted().at(-1), {
      type: "failed",
      digests: digests,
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
          clockOrigin: Date.now() - performance.now(),
          localTermHashSeed: 456,
          scripts: [scriptA],
          timeOffset: 789n,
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

      sinon.stub(Date, "now").returns(50_000);
      sinon.stub(performance, "now").returns(200);

      start({clockOrigin: 40_000, scripts: [scriptA]});

      const expected = {
        assetManifest: assetManifest,
        clientCreation: 123,
        clockOffset: 9_800,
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

      assertFailed("Error: my_error", ["BBBBBBBB"]);
    });

    it("fails when the definition raises", () => {
      scriptBodies[scriptB.path] = () =>
        announce(() => {
          throw new Error("my_error");
        });

      send({type: "load", script: scriptB});

      assertFailed("Error: my_error", ["BBBBBBBB"]);
    });

    it("fails when the script doesn't announce itself", () => {
      scriptBodies[scriptB.path] = () => {};

      send({type: "load", script: scriptB});

      assertFailed(
        `HologramRuntimeError: Failed to run script: 0 of 1 announced themselves: ${scriptB.path}`,
        ["BBBBBBBB"],
      );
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
      send({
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
      ERTS.scheduler = Scheduler;
      Scheduler.reset();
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
      Scheduler.reset();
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

      assert.equal(WorkerRuntime.startedCalls.size, 0);
    });

    it("answers a function that pauses once it returns", async () => {
      call(1, "pausing", [a]);
      await waitForEventLoop();

      assert.deepStrictEqual(posted(), []);
      assert.deepStrictEqual([...WorkerRuntime.startedCalls], [1]);

      resume(paused[0], b);
      await waitForEventLoop();

      assertAnswer({
        type: "result",
        id: 1,
        result: Serializer.serialize(Type.tuple([a, b]), "client"),
      });

      assert.equal(WorkerRuntime.startedCalls.size, 0);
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
      assert.equal(WorkerRuntime.startedCalls.size, 0);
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
      assert.equal(WorkerRuntime.startedCalls.size, 0);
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

      assert.equal(WorkerRuntime.startedCalls.size, 0);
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
      send({type: "call", id: 1, call: "["});
      await waitForEventLoop();

      assert.lengthOf(posted(), 1);
      assert.equal(posted()[0].type, "errored");
      assert.equal(posted()[0].name, "SyntaxError");
      assert.equal(WorkerRuntime.startedCalls.size, 0);
    });

    it("finds a function of a script loaded just before", async () => {
      scriptBodies[scriptB.path] = () =>
        announce(() => define("loaded", 0, () => a));

      send({type: "load", script: scriptB});
      call(1, "loaded");
      await waitForEventLoop();

      assertAnswer({
        type: "result",
        id: 1,
        result: Serializer.serialize(a, "client"),
      });
    });

    it("after a failure, answers the started calls and runs no new one", async () => {
      const queued = sinon.spy(() => a);
      define("queued", 0, queued);

      scriptBodies[scriptB.path] = () => {
        throw new Error("my_error");
      };

      call(1, "pair", [a, b]);
      await waitForEventLoop();
      globalThis.postMessage.resetHistory();

      call(2, "pausing", [a]);
      send({type: "load", script: scriptB});
      call(3, "queued");
      await waitForEventLoop();

      assertAnswer({
        type: "failed",
        digests: ["BBBBBBBB"],
        reason: "Error: my_error",
        startedCalls: [2],
      });

      globalThis.postMessage.resetHistory();
      resume(paused[0], b);
      await waitForEventLoop();

      assertAnswer({
        type: "result",
        id: 2,
        result: Serializer.serialize(Type.tuple([a, b]), "client"),
      });

      sinon.assert.notCalled(queued);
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
