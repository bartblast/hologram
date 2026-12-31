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
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramRuntimeError from "../../../assets/js/errors/runtime_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import PortedFunctions from "../../../assets/js/ported_functions.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import ScriptRegistry from "../../../assets/js/script_registry.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import TrustedTypes from "../../../assets/js/trusted_types.mjs";
import Type from "../../../assets/js/type.mjs";
import WorkerLostError from "../../../assets/js/errors/worker_lost_error.mjs";
import WorkerPool from "../../../assets/js/erts/worker_pool.mjs";
import WorkerRuntime from "../../../assets/js/erts/worker_runtime.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("WorkerPool", () => {
  const RUNTIME_PATH = "/hologram/runtime-RRRRRRRR.js";

  const assetManifest = {
    "assets/app.css": "/assets/app-AAAAAAAA.css",
    "hologram/runtime.js": RUNTIME_PATH,
  };

  const scriptA = {digest: "AAAAAAAA", path: "/hologram/page-A-AAAAAAAA.js"};
  const scriptB = {digest: "BBBBBBBB", path: "/hologram/chunk-BBBBBBBB.js"};

  const module = Type.atom("worker_pool_test");
  const fun = Type.atom("my_fun");
  const a = Type.atom("a");
  const b = Type.atom("b");
  const args = Type.list([a, b]);

  // Statics and globals that the pool, the worker's side or a test sets, all of them shared with the other test files.
  const SAVED = [
    [AssetPathRegistry, ["entries", "manifest"]],
    [ERTS, ["clockOffset", "keptTimeOffset", "localTermHashSeed", "scheduler"]],
    [NodeTable, ["clientCreation"]],
    [ScriptRegistry, ["paths", "statuses"]],
    [TrustedTypes, ["cachedPolicy"]],
    [
      WorkerPool,
      [
        "failures",
        "maxSize",
        "nextCallId",
        "nextId",
        "releasedDigests",
        "scripts",
        "workers",
      ],
    ],
    [WorkerRuntime, ["dataLayer", "hasFailed", "startedCalls"]],
    [globalThis, ["Worker", "importScripts", "navigator", "postMessage"]],
    [globalThis.Hologram, ["assetManifest", "pendingScripts", "sync"]],
  ];

  // The workers created, in order.
  let created, restoreSaved;

  class FakeWorker {
    isTerminated = false;
    listeners = {};
    posted = [];

    constructor(url) {
      this.url = url;
      created.push(this);
    }

    addEventListener(type, listener) {
      this.listeners[type] = listener;
    }

    // Copies the message, as a browser does, so a later change of what was posted doesn't show here.
    postMessage(message) {
      this.posted.push(structuredClone(message));
    }

    terminate() {
      this.isTerminated = true;
    }

    // What the worker does, called by the tests.

    fail(digests = [], startedCalls = []) {
      this.send({
        type: "failed",
        digests: digests,
        reason: "my_reason",
        startedCalls: startedCalls,
      });
    }

    raiseError(message = "my_message") {
      this.listeners.error({message: message});
    }

    send(message) {
      this.listeners.message({data: message});
    }
  }

  // The messages the worker was sent after its start.
  const postedAfterStart = (worker) => worker.posted.slice(1);

  const startWorkers = (count) => {
    for (let i = 0; i < count; i++) {
      WorkerPool.startWorker();
    }

    return created;
  };

  const call = (id = 0) => WorkerPool.call(id, module, fun, args);

  const result = (id, term) => ({
    type: "result",
    id: id,
    result: Serializer.serialize(term, "client"),
  });

  // What the promise rejects with.
  const rejection = (promise) =>
    promise.then(
      () => assert.fail("the promise should have rejected"),
      (error) => error,
    );

  const assertNeverRan = async (promise, reason) => {
    const error = await rejection(promise);

    assert.instanceOf(error, WorkerLostError);
    assert.equal(error.name, "WorkerLostError");

    assert.equal(
      error.message,
      `The work never ran, because its web worker was lost: ${reason}`,
    );
  };

  const assertWarned = (...messages) =>
    assert.deepStrictEqual(
      console.warn.args,
      messages.map((message) => [message]),
    );

  const LOST_WARNING =
    "Hologram: lost a web worker, the app goes on without it: my_reason";

  const START_ERROR = `${RUNTIME_PATH} couldn't be fetched, was blocked by the Content Security Policy or threw an error`;

  const assertLost = (id) => {
    assert.isTrue(created[id].isTerminated);
    assert.isFalse(WorkerPool.workers.has(id));
    assert.lengthOf(WorkerPool.failures, 1);
  };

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

    created = [];

    AssetPathRegistry.entries = null;
    AssetPathRegistry.manifest = null;
    TrustedTypes.cachedPolicy = null;

    WorkerPool.failures = [];
    WorkerPool.maxSize = 3;
    WorkerPool.nextCallId = 0;
    WorkerPool.nextId = 0;
    WorkerPool.releasedDigests = new Set();
    WorkerPool.scripts = [];
    WorkerPool.workers = new Map();

    globalThis.Worker = FakeWorker;
    globalThis.Hologram.assetManifest = assetManifest;

    sinon.stub(console, "warn");
  });

  afterEach(() => {
    sinon.restore();
    restoreSaved();
  });

  it("gives the entry file the worker's side", () => {
    assert.strictEqual(WorkerPool.runtime, WorkerRuntime);
  });

  describe("addScript()", () => {
    it("loads the script in every worker, also in a starting one", () => {
      const workers = startWorkers(2);
      workers[0].send({type: "ready"});

      WorkerPool.addScript(scriptA);
      WorkerPool.addScript(scriptB);

      for (const worker of workers) {
        assert.deepStrictEqual(postedAfterStart(worker), [
          {type: "load", script: scriptA},
          {type: "load", script: scriptB},
        ]);
      }
    });

    it("ignores a script that was released before it was defined", () => {
      const [worker] = startWorkers(1);

      WorkerPool.releaseScripts([scriptA.digest]);
      WorkerPool.addScript(scriptA);

      assert.deepStrictEqual(WorkerPool.scripts, []);

      assert.deepStrictEqual(postedAfterStart(worker), [
        {type: "release", digests: [scriptA.digest]},
      ]);
    });
  });

  describe("call()", () => {
    it("posts the call and resolves with the result", async () => {
      const [worker] = startWorkers(1);
      worker.send({type: "ready"});

      const promise = call();
      const [message] = postedAfterStart(worker);

      assert.deepStrictEqual(message, {
        type: "call",
        id: 0,
        call: Serializer.serialize(Type.tuple([module, fun, args]), "client"),
      });

      worker.send(result(0, Type.tuple([a, b])));

      assert.deepStrictEqual(await promise, Type.tuple([a, b]));
      assert.equal(WorkerPool.workers.get(0).calls.size, 0);
      assert.isFalse(worker.isTerminated);
    });

    it("gives each answer to its own call", async () => {
      const workers = startWorkers(2);
      const promises = [call(0), call(0), call(1)];

      workers[1].send(result(2, Type.integer(2)));
      workers[0].send(result(1, Type.integer(1)));
      workers[0].send(result(0, Type.integer(0)));

      assert.deepStrictEqual(
        await Promise.all(promises),
        [0, 1, 2].map((number) => Type.integer(number)),
      );
    });

    it("posts to a starting worker at once, after its start and scripts", () => {
      const [worker] = startWorkers(1);

      WorkerPool.addScript(scriptA);
      call();

      assert.deepStrictEqual(
        worker.posted.map(({type}) => type),
        ["start", "load", "call"],
      );
    });

    for (const [kind, value] of [
      ["error", Type.errorStruct("ArgumentError", "my_message")],
      ["exit", a],
      ["throw", a],
    ]) {
      it(`rejects with a boxed error of kind ${kind}`, async () => {
        const [worker] = startWorkers(1);
        const promise = call();

        worker.send({
          type: "raised",
          id: 0,
          error: Serializer.serialize(
            Type.tuple([Type.atom(kind), value]),
            "client",
          ),
        });

        const error = await rejection(promise);

        assert.instanceOf(error, HologramBoxedError);
        assert.deepStrictEqual(error.kind, Type.atom(kind));
        assert.deepStrictEqual(error.value, value);
      });
    }

    it("rejects with the name and message of any other error", async () => {
      const [worker] = startWorkers(1);
      const promise = call();

      worker.send({
        type: "errored",
        id: 0,
        name: "TypeError",
        message: "my_message",
      });

      const error = await rejection(promise);

      assert.instanceOf(error, HologramRuntimeError);
      assert.equal(error.message, "TypeError: my_message");
    });

    it("rejects when the answer can't be read", async () => {
      const [worker] = startWorkers(1);
      const promise = call();

      worker.send({type: "result", id: 0, result: "["});

      assert.instanceOf(await rejection(promise), SyntaxError);
      assert.equal(WorkerPool.workers.get(0).calls.size, 0);
    });

    it("rejects, posting nothing, when an argument can't be serialized", async () => {
      const [worker] = startWorkers(1);

      const error = await rejection(
        WorkerPool.call(0, module, fun, Type.list([Symbol("my_symbol")])),
      );

      assert.instanceOf(error, HologramRuntimeError);

      assert.equal(
        error.message,
        'type "symbol" is not supported by the serializer',
      );

      assert.deepStrictEqual(postedAfterStart(worker), []);
      assert.equal(WorkerPool.workers.get(0).calls.size, 0);
    });

    it("rejects when there's no such worker, or no more", async () => {
      await assertNeverRan(call(7), "worker 7 isn't running");

      const [worker] = startWorkers(1);
      worker.fail();

      await assertNeverRan(call(0), "worker 0 isn't running");
      assert.deepStrictEqual(postedAfterStart(worker), []);
    });

    it("rejects the calls of a worker lost while starting", async () => {
      const [worker] = startWorkers(1);
      const promises = [call(), call()];

      worker.raiseError();

      for (const promise of promises) {
        await assertNeverRan(promise, `${START_ERROR}: my_message`);
      }

      assert.isTrue(worker.isTerminated);
    });

    it("rejects all the calls of a failed worker that had started none", async () => {
      const [worker] = startWorkers(1);
      const promises = [call(), call()];

      worker.fail();

      for (const promise of promises) {
        await assertNeverRan(promise, "my_reason");
      }

      assert.isTrue(worker.isTerminated);
    });

    it("lets a failed worker finish the calls it had started", async () => {
      const [worker] = startWorkers(1);
      worker.send({type: "ready"});

      const promises = [call(), call(), call()];
      worker.fail([], [0, 2]);

      await assertNeverRan(promises[1], "my_reason");
      assert.isFalse(WorkerPool.workers.has(0));
      assert.isFalse(worker.isTerminated);

      worker.send(result(2, b));
      assert.deepStrictEqual(await promises[2], b);
      assert.isFalse(worker.isTerminated);

      worker.send({
        type: "errored",
        id: 0,
        name: "TypeError",
        message: "my_message",
      });

      assert.instanceOf(await rejection(promises[0]), HologramRuntimeError);
      assert.isTrue(worker.isTerminated);
    });

    it("leaves the calls of the other workers alone", async () => {
      const workers = startWorkers(2);
      const promise = call(1);

      workers[0].fail();
      workers[1].send(result(0, a));

      assert.deepStrictEqual(await promise, a);
    });
  });

  // Both sides run here, in one realm. What they post is copied, and delivered later and in order, as
  // a browser does.
  describe("call() with the worker's side", () => {
    class JoinedWorker extends FakeWorker {
      constructor(url) {
        super(url);

        globalThis.postMessage = (message) => {
          const copy = structuredClone(message);
          queueMicrotask(() => this.send(copy));
        };
      }

      postMessage(message) {
        super.postMessage(message);

        const copy = structuredClone(message);
        queueMicrotask(() => WorkerRuntime.handleMessage({data: copy}));
      }
    }

    const define = (name, arity, jsFunction) =>
      Interpreter.defineErlangFunction(
        "worker_pool_test",
        name,
        arity,
        jsFunction,
      );

    beforeEach(() => {
      ERTS.scheduler = Scheduler;
      Scheduler.reset();

      ScriptRegistry.paths = new Map();
      ScriptRegistry.statuses = new Map();

      WorkerRuntime.dataLayer = null;
      WorkerRuntime.hasFailed = false;
      WorkerRuntime.startedCalls = new Set();

      globalThis.Hologram.pendingScripts = [];
      globalThis.Hologram.sync = null;
      globalThis.Worker = JoinedWorker;

      sinon.stub(PortedFunctions, "define");

      // Any other function of the module is missing, not the whole module.
      define("pair", 2, (left, right) => Type.tuple([left, right]));

      WorkerPool.startWorker();
    });

    afterEach(() => {
      Scheduler.reset();
      delete globalThis.Erlang_Worker_Pool_Test;
    });

    it("returns", async () => {
      const promise = WorkerPool.call(0, module, Type.atom("pair"), args);

      assert.deepStrictEqual(await promise, Type.tuple([a, b]));
      assert.equal(WorkerPool.workers.get(0).state, "ready");
    });

    it("raises", async () => {
      const struct = Type.errorStruct("ArgumentError", "my_message");

      define("my_fun", 2, () => {
        throw new HologramBoxedError(struct);
      });

      const error = await rejection(call());

      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.struct, struct);
      assert.include(error.message, "** (ArgumentError) my_message");
    });

    it("tells which function is missing", async () => {
      const error = await rejection(call());

      assert.instanceOf(error, HologramBoxedError);
      assert.isTrue(Type.isStruct(error.struct, "UndefinedFunctionError"));

      assert.include(error.text, ":worker_pool_test.my_fun/2 is undefined");
    });

    it("finds a function of a script added just before", async () => {
      globalThis.importScripts = sinon.spy(() =>
        globalThis.Hologram.pendingScripts.push({
          define: () => define("my_fun", 2, (_left, right) => right),
          digest: undefined,
        }),
      );

      WorkerPool.addScript(scriptA);

      assert.deepStrictEqual(await call(), b);
      sinon.assert.calledOnceWithExactly(
        globalThis.importScripts,
        scriptA.path,
      );
    });

    it("never runs behind a script that can't be loaded", async () => {
      const spy = sinon.spy(() => a);
      define("my_fun", 2, spy);

      globalThis.importScripts = () => {
        throw new Error("my_error");
      };

      WorkerPool.addScript(scriptA);

      await assertNeverRan(call(), "Error: my_error");
      await waitForEventLoop();

      sinon.assert.notCalled(spy);
      assertLost(0);
    });
  });

  describe("isAvailable()", () => {
    it("is true before the first worker", () => {
      assert.isTrue(WorkerPool.isAvailable());
    });

    it("is true with a starting or a ready worker", () => {
      const [worker] = startWorkers(1);
      assert.isTrue(WorkerPool.isAvailable());

      worker.send({type: "ready"});
      assert.isTrue(WorkerPool.isAvailable());
    });

    it("is true when the pool is full", () => {
      startWorkers(3);
      assert.isTrue(WorkerPool.isAvailable());
    });

    it("is true as long as one worker is left after a failure", () => {
      const workers = startWorkers(2);

      workers[0].fail();
      assert.isTrue(WorkerPool.isAvailable());

      workers[1].fail();
      assert.isFalse(WorkerPool.isAvailable());
    });

    it("is false when the first worker couldn't be created", () => {
      globalThis.Worker = sinon.stub().throws(new TypeError("my_message"));
      WorkerPool.startWorker();

      assert.isFalse(WorkerPool.isAvailable());
    });
  });

  describe("maxSize", () => {
    const setNavigator = (value) =>
      Object.defineProperty(globalThis, "navigator", {
        configurable: true,
        value: value,
      });

    // The query makes a new copy of the module, which works out its size again.

    it("is the number of the logical processors", async () => {
      setNavigator({hardwareConcurrency: 7});

      const module =
        await import("../../../assets/js/erts/worker_pool.mjs?with-concurrency");

      assert.equal(module.default.maxSize, 7);
    });

    it("is 1 when the browser doesn't give the number", async () => {
      setNavigator({});

      const module =
        await import("../../../assets/js/erts/worker_pool.mjs?without-concurrency");

      assert.equal(module.default.maxSize, 1);
    });
  });

  describe("releaseScripts()", () => {
    it("tells every worker, and a later one doesn't load the scripts", () => {
      const workers = startWorkers(2);
      WorkerPool.addScript(scriptA);
      WorkerPool.addScript(scriptB);

      // LiveReload keeps the digests in a set.
      WorkerPool.releaseScripts(new Set([scriptA.digest]));

      for (const worker of workers) {
        assert.deepStrictEqual(postedAfterStart(worker).at(-1), {
          type: "release",
          digests: [scriptA.digest],
        });
      }

      WorkerPool.startWorker();
      assert.deepStrictEqual(created[2].posted[0].scripts, [scriptB]);
    });
  });

  describe("startWorker()", () => {
    it("runs the page's runtime script and starts it with the page's values", () => {
      WorkerPool.addScript(scriptA);
      WorkerPool.addScript(scriptB);
      ERTS.keptTimeOffset = null;

      sinon.stub(Date, "now").returns(50_000);
      sinon.stub(performance, "now").returns(200);

      assert.equal(WorkerPool.startWorker(), 0);

      const [worker] = created;
      assert.equal(worker.url, RUNTIME_PATH);

      assert.typeOf(ERTS.keptTimeOffset, "bigint");

      assert.deepStrictEqual(worker.posted, [
        {
          type: "start",
          assetManifest: assetManifest,
          clientCreation: NodeTable.clientCreation,
          clockOrigin: 49_800,
          localTermHashSeed: ERTS.localTermHashSeed,
          scripts: [scriptA, scriptB],
          timeOffset: ERTS.keptTimeOffset,
        },
      ]);
    });

    it("sends a clock origin that counts how far the page's monotonic time was moved up", () => {
      sinon.stub(Date, "now").returns(50_000);
      sinon.stub(performance, "now").returns(200);
      ERTS.clockOffset = 30;

      WorkerPool.startWorker();

      assert.equal(created[0].posted[0].clockOrigin, 49_770);
    });

    it("sends an up-to-date time offset", () => {
      ERTS.keptTimeOffset = 0n;
      WorkerPool.startWorker();

      assert.notEqual(ERTS.keptTimeOffset, 0n);
      assert.equal(created[0].posted[0].timeOffset, ERTS.keptTimeOffset);
    });

    it("keeps the monotonic time of a worker in step when the OS clock moved after the page loaded", () => {
      const now = sinon.stub(performance, "now");
      const timeOrigin = sinon.stub(performance, "timeOrigin");

      // The page loaded 5 s ago, and the OS clock was moved an hour ahead since then.
      const pageLoadedAt = 1_000_000;
      const wallNow = pageLoadedAt + 5_000 + 3_600_000;

      sinon.stub(Date, "now").returns(wallNow);
      now.returns(5_000);
      timeOrigin.value(pageLoadedAt);

      WorkerPool.startWorker();

      // The worker started 20 ms ago, after the OS clock was moved.
      now.returns(20);
      timeOrigin.value(wallNow - 20);

      sinon.stub(PortedFunctions, "define");
      globalThis.Hologram.sync = null;
      globalThis.postMessage = sinon.spy();
      WorkerRuntime.hasFailed = false;

      WorkerRuntime.handleMessage({data: created[0].posted[0]});

      sinon.assert.calledOnceWithExactly(globalThis.postMessage, {
        type: "ready",
      });

      assert.equal(performance.now() + ERTS.clockOffset, 5_000);
    });

    it("sends the asset paths that a live reload of the CSS replaced", () => {
      AssetPathRegistry.populate(assetManifest);
      AssetPathRegistry.replaceAppEntries({"assets/app.css": "/assets/b.css"});

      WorkerPool.startWorker();

      assert.deepStrictEqual(created[0].posted[0].assetManifest, {
        "assets/app.css": "/assets/b.css",
        "hologram/runtime.js": RUNTIME_PATH,
      });
    });

    it("gives the URL through the Trusted Types policy", () => {
      const trustedUrl = {};
      const createScriptURL = sinon.stub().returns(trustedUrl);
      TrustedTypes.cachedPolicy = {createScriptURL: createScriptURL};

      WorkerPool.startWorker();

      sinon.assert.calledOnceWithExactly(createScriptURL, RUNTIME_PATH);
      assert.strictEqual(created[0].url, trustedUrl);
    });

    it("starts no more workers than the maximum", () => {
      const ids = [1, 2, 3, 4].map(() => WorkerPool.startWorker());

      assert.deepStrictEqual(ids, [0, 1, 2, null]);
      assert.lengthOf(created, 3);
      assert.deepStrictEqual(WorkerPool.failures, []);
    });

    it("returns null when the worker can't be created, and doesn't try again", () => {
      const [worker] = startWorkers(1);
      const constructor = sinon.stub().throws(new TypeError("my_message"));
      globalThis.Worker = constructor;

      assert.isNull(WorkerPool.startWorker());
      assert.isNull(WorkerPool.startWorker());

      sinon.assert.calledOnce(constructor);
      assert.deepStrictEqual([...WorkerPool.workers.keys()], [0]);
      assert.isFalse(worker.isTerminated);

      assertWarned(
        "Hologram: can't create a web worker, the app goes on without it: TypeError: my_message",
      );
    });
  });

  describe("updateAssetPaths()", () => {
    it("sends the registry's manifest to every worker", () => {
      const workers = startWorkers(2);
      const newManifest = {"assets/app.css": "/assets/b.css"};
      AssetPathRegistry.populate(newManifest);

      WorkerPool.updateAssetPaths();

      for (const worker of workers) {
        assert.deepStrictEqual(postedAfterStart(worker), [
          {type: "assets", assetManifest: newManifest},
        ]);
      }
    });
  });

  describe("workers", () => {
    it("are starting until they say they're ready", () => {
      const [worker] = startWorkers(1);
      assert.equal(WorkerPool.workers.get(0).state, "starting");

      worker.send({type: "ready"});
      assert.equal(WorkerPool.workers.get(0).state, "ready");
    });

    it("are lost on an error while starting", () => {
      const [worker] = startWorkers(1);
      worker.raiseError();

      assertLost(0);

      assertWarned(
        `Hologram: lost a web worker, the app goes on without it: ${START_ERROR}: my_message`,
      );
    });

    it("are lost on an error without a message, like for a blocked script", () => {
      const [worker] = startWorkers(1);
      worker.raiseError("");

      assertLost(0);

      assertWarned(
        `Hologram: lost a web worker, the app goes on without it: ${START_ERROR}`,
      );
    });

    it("stay on an error when ready", () => {
      const [worker] = startWorkers(1);
      worker.send({type: "ready"});
      worker.raiseError();

      assert.isFalse(worker.isTerminated);
      assert.isTrue(WorkerPool.workers.has(0));
      assert.deepStrictEqual(WorkerPool.failures, []);
      assertWarned();
    });

    for (const state of ["starting", "ready"]) {
      it(`are lost when they fail while ${state}`, () => {
        const [worker] = startWorkers(1);

        if (state === "ready") {
          worker.send({type: "ready"});
        }

        worker.fail();

        assertLost(0);
        assertWarned(LOST_WARNING);
      });
    }

    it("get nothing after they're lost, while the others go on", () => {
      const workers = startWorkers(2);
      workers[0].fail();

      WorkerPool.addScript(scriptA);
      WorkerPool.releaseScripts([scriptA.digest]);
      WorkerPool.updateAssetPaths();

      assert.deepStrictEqual(postedAfterStart(workers[0]), []);

      assert.deepStrictEqual(
        postedAfterStart(workers[1]).map(({type}) => type),
        ["load", "release", "assets"],
      );

      assert.isFalse(workers[1].isTerminated);
    });

    it("aren't replaced after one is lost", () => {
      startWorkers(1)[0].fail();

      assert.isNull(WorkerPool.startWorker());
      assert.lengthOf(created, 1);
    });

    describe("lost over a script", () => {
      beforeEach(() => {
        WorkerPool.addScript(scriptA);
        WorkerPool.addScript(scriptB);
      });

      const assertStartsAgain = () => {
        assert.isTrue(WorkerPool.isAvailable());
        assert.equal(WorkerPool.startWorker(), 1);
        assert.deepStrictEqual(created[1].posted[0].scripts, [scriptB]);
      };

      const assertStartsNoMore = () => {
        assert.isFalse(WorkerPool.isAvailable());
        assert.isNull(WorkerPool.startWorker());
      };

      it("are replaced once the script is released", () => {
        startWorkers(1)[0].fail([scriptA.digest, scriptB.digest]);
        assertStartsNoMore();

        WorkerPool.releaseScripts([scriptA.digest]);
        assertStartsAgain();
      });

      it("are replaced when the script was released before they failed", () => {
        const [worker] = startWorkers(1);
        WorkerPool.releaseScripts([scriptA.digest]);
        worker.fail([scriptA.digest, scriptB.digest]);

        assert.isTrue(worker.isTerminated);
        assertWarned();
        assertStartsAgain();
      });

      it("aren't replaced when another script is released, before or after", () => {
        const [worker] = startWorkers(1);

        WorkerPool.releaseScripts(["CCCCCCCC"]);
        worker.fail([scriptA.digest]);
        assertStartsNoMore();

        WorkerPool.releaseScripts([scriptB.digest]);
        assertStartsNoMore();
      });

      it("aren't replaced while another worker's failure still counts", () => {
        const workers = startWorkers(2);
        workers[0].fail([scriptA.digest]);
        workers[1].fail([scriptB.digest]);

        WorkerPool.releaseScripts([scriptA.digest]);
        assertStartsNoMore();

        WorkerPool.releaseScripts([scriptB.digest]);
        assert.equal(WorkerPool.startWorker(), 2);
      });

      it("aren't replaced after a failure without digests", () => {
        startWorkers(1)[0].fail();

        WorkerPool.releaseScripts([scriptA.digest, scriptB.digest]);
        assertStartsNoMore();
      });

      it("aren't replaced after an error while starting", () => {
        startWorkers(1)[0].raiseError();

        WorkerPool.releaseScripts([scriptA.digest, scriptB.digest]);
        assertStartsNoMore();
      });
    });

    it("are ignored after they're lost", async () => {
      const [worker] = startWorkers(1);
      const promise = call();
      worker.fail();

      worker.raiseError();
      worker.send({type: "ready"});
      worker.send(result(0, a));
      worker.fail();

      assert.equal(WorkerPool.workers.size, 0);
      assertWarned(LOST_WARNING);
      await assertNeverRan(promise, "my_reason");
    });
  });
});
