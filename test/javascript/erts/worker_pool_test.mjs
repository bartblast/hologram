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
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import OsEnv from "../../../assets/js/erts/os_env.mjs";
import PortedFunctions from "../../../assets/js/ported_functions.mjs";
import ProcessNumber from "../../../assets/js/erts/process_number.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import SharedState from "../../../assets/js/erts/shared_state.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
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

  // As the pool keeps them, and gives them to the workers.
  const currentA = {...scriptA, isOutdated: false};
  const currentB = {...scriptB, isOutdated: false};

  const module = Type.atom("worker_pool_test");
  const fun = Type.atom("my_fun");
  const a = Type.atom("a");
  const b = Type.atom("b");
  const args = Type.list([a, b]);

  // Statics and globals that the pool, the worker's side or a test sets, all of them shared with the other test files.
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
    [Threads, ["handlers"]],
    [TrustedTypes, ["cachedPolicy"]],
    [
      WorkerPool,
      [
        "calls",
        "failures",
        "heldPorts",
        "maxSize",
        "nextCallId",
        "releasedDigests",
        "scripts",
        "startTimers",
        "workers",
      ],
    ],
    [globalThis, ["Worker", "navigator", "postMessage"]],
    [globalThis.Hologram, ["assetManifest", "sync"]],
  ];

  // The workers created, in order.
  let created, restoreSaved;

  // Copies what it's sent and moves the ports, as a browser does.
  class FakeWorker {
    isTerminated = false;
    listeners = {};
    ports = new Map();
    posted = [];

    // The envelopes that came to the worker's ports, by the peer slot.
    received = new Map();

    constructor(url) {
      this.url = url;
      created.push(this);
    }

    addEventListener(type, listener) {
      this.listeners[type] = listener;
    }

    postMessage(message, transfer = []) {
      const copy = structuredClone(message, {transfer: transfer});
      this.posted.push(copy);

      if (copy.type === "connect") {
        copy.ports.forEach(([peerSlot, port]) => {
          const envelopes = [];
          this.ports.set(peerSlot, port);
          this.received.set(peerSlot, envelopes);
          port.onmessage = ({data}) => envelopes.push(data);
        });
      }
    }

    terminate() {
      this.isTerminated = true;
    }

    // What the worker does, called by the tests.

    answer(id, answer) {
      this.post(0, {type: "callAnswer", id: id, answer: answer});
    }

    // Fails to load a script. A ready worker tells it over its channel, so the page hears of it later.
    fail(digests = []) {
      const message = {type: "failed", digests: digests, reason: "my_reason"};

      if (this.ports.size === 0) {
        this.send(message);
      } else {
        this.post(0, message);
      }
    }

    getReady() {
      this.send({type: "ready"});
    }

    raiseError(message = "my_message") {
      this.listeners.error({message: message});
    }

    // Sends the body over the channel to the peer slot.
    post(peerSlot, body) {
      this.ports.get(peerSlot).postMessage({
        body: body,
        clock: 0,
        knows: {entries: [], spawns: []},
        now: 0,
      });
    }

    send(message) {
      this.listeners.message({data: message});
    }
  }

  const waitUntil = async (condition) => {
    while (!condition()) {
      await waitForEventLoop();
    }
  };

  const waitUntilRetired = (slot) =>
    waitUntil(() => Threads.slotStates.get(slot) === "retired");

  // Returns the bodies that the worker got from the peer slot, once there are that many.
  const receive = async (worker, count, peerSlot = 0) => {
    const envelopes = worker.received.get(peerSlot);
    await waitUntil(() => envelopes.length >= count);

    return envelopes.map(({body}) => body);
  };

  // The same without the numbers of the entries, and without the entries about the slots' states.
  const receiveWork = async (worker, count) => {
    const isWork = ({body}) => body.kind !== "slot";
    const envelopes = worker.received.get(0);
    await waitUntil(() => envelopes.filter(isWork).length >= count);

    return envelopes
      .filter(isWork)
      .map(({body: {number: _number, origin: _origin, ...fields}}) => fields);
  };

  // Resolves with the bodies of a type that reach the page, once there are that many. Each comes with
  // the slot it was sent to and the one it came from.
  const collectOnPage = (type) => {
    const handled = [];

    Threads.handlers[type] = (body, peerSlot, slot) =>
      handled.push([slot, peerSlot, body.name]);

    return async (count) => {
      await waitUntil(() => handled.length >= count);
      return handled;
    };
  };

  const startWorkers = (count) => {
    for (let i = 0; i < count; i++) {
      WorkerPool.startWorker();
    }

    return created;
  };

  const startReadyWorkers = (count) => {
    const workers = startWorkers(count);
    workers.forEach((worker) => worker.getReady());

    return workers;
  };

  const slotStates = () => Object.fromEntries(Threads.slotStates);

  const call = (slot = 1) => WorkerPool.call(slot, module, fun, args);

  const result = (term) => ({
    type: "result",
    result: Serializer.serialize(term, "client"),
  });

  // Leaves the channels and the other clocks real. waitForEventLoop() works again after the restore().
  const useFakeTimers = () =>
    sinon.useFakeTimers({toFake: ["clearTimeout", "setTimeout"]});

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

  const LIMIT_WARNING =
    "Hologram: lost a web worker, the app goes on without it: it wasn't ready after 10 seconds";

  const STAND_IN_REASON = "the page stands in for it, as it couldn't start";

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

    Scheduler.reset();
    Threads.reset();
    Threads.handlers = {};
    ERTS.clockFloor = 0;
    ERTS.clockOffset = 0;
    ERTS.scheduler = Scheduler;
    ERTS.threads = Threads;
    ERTS.workerPool = WorkerPool;

    WorkerPool.calls = new Map();
    WorkerPool.failures = [];
    WorkerPool.heldPorts = new Map();
    WorkerPool.maxSize = 3;
    WorkerPool.nextCallId = 0;
    WorkerPool.releasedDigests = new Set();
    WorkerPool.scripts = [];
    WorkerPool.startTimers = new Map();
    WorkerPool.workers = new Map();

    globalThis.Worker = FakeWorker;
    globalThis.Hologram.assetManifest = assetManifest;

    sinon.stub(console, "warn");
  });

  afterEach(() => {
    // Before the real clearTimeout() is back, for the tests with fake timers.
    WorkerPool.startTimers.forEach((timer) => clearTimeout(timer));

    sinon.restore();
    SharedState.reset();
    OsEnv.clear();

    WorkerPool.heldPorts.forEach((ports) =>
      ports.forEach((port) => port.close()),
    );

    created.forEach(({ports}) => ports.forEach((port) => port.close()));

    Scheduler.reset();
    Threads.reset();
    restoreSaved();
  });

  it("gives the entry file the worker's side", () => {
    assert.strictEqual(WorkerPool.runtime, WorkerRuntime);
  });

  describe("addScript()", () => {
    it("loads the script in every worker, also in a starting one", async () => {
      const workers = startWorkers(2);
      workers[0].getReady();

      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, false);
      workers[1].getReady();

      for (const worker of workers) {
        assert.deepStrictEqual(await receiveWork(worker, 2), [
          {type: "entry", kind: "load", script: currentA},
          {type: "entry", kind: "load", script: currentB},
        ]);
      }
    });

    it("ignores a script that was released before it was defined", async () => {
      const [worker] = startReadyWorkers(1);

      WorkerPool.releaseScripts([scriptA.digest]);
      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, false);

      assert.deepStrictEqual(WorkerPool.scripts, [currentB]);

      assert.deepStrictEqual(await receiveWork(worker, 1), [
        {type: "entry", kind: "load", script: currentB},
      ]);
    });

    it("moves a script that the page defined again to the end, as a current one", async () => {
      const [worker] = startReadyWorkers(1);
      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, false);

      WorkerPool.outdateScripts({
        forgotten: [],
        outdated: [scriptA.digest, scriptB.digest],
      });

      WorkerPool.addScript(scriptA, false);

      assert.deepStrictEqual(WorkerPool.scripts, [
        {...scriptB, isOutdated: true},
        currentA,
      ]);

      assert.deepStrictEqual((await receiveWork(worker, 3)).slice(2), [
        {type: "entry", kind: "load", script: currentA},
      ]);
    });

    it("marks a script that is outdated when it's defined", async () => {
      const [worker] = startReadyWorkers(1);
      const outdatedB = {...scriptB, isOutdated: true};

      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, true);

      assert.deepStrictEqual(WorkerPool.scripts, [currentA, outdatedB]);

      assert.deepStrictEqual((await receiveWork(worker, 2)).slice(1), [
        {type: "entry", kind: "load", script: outdatedB},
      ]);
    });
  });

  describe("call()", () => {
    it("posts the call and resolves with the result", async () => {
      const [worker] = startReadyWorkers(1);
      const promise = call();

      assert.deepStrictEqual(await receiveWork(worker, 1), [
        {
          type: "call",
          id: 0,
          call: Serializer.serialize(Type.tuple([module, fun, args]), "client"),
        },
      ]);

      worker.answer(0, result(Type.tuple([a, b])));

      assert.deepStrictEqual(await promise, Type.tuple([a, b]));
      assert.equal(WorkerPool.calls.size, 0);
    });

    it("gives each answer to its own call", async () => {
      const workers = startReadyWorkers(2);
      const promises = [call(1), call(1), call(2)];

      workers[1].answer(2, result(Type.integer(2)));
      workers[0].answer(1, result(Type.integer(1)));
      workers[0].answer(0, result(Type.integer(0)));

      assert.deepStrictEqual(
        await Promise.all(promises),
        [0, 1, 2].map((number) => Type.integer(number)),
      );
    });

    it("comes after the scripts added before it", async () => {
      const [worker] = startWorkers(1);

      WorkerPool.addScript(scriptA, false);
      call();
      worker.getReady();

      assert.deepStrictEqual(
        (await receiveWork(worker, 2)).map(({kind, type}) => kind ?? type),
        ["load", "call"],
      );
    });

    for (const [kind, value] of [
      ["error", Type.errorStruct("ArgumentError", "my_message")],
      ["exit", a],
      ["throw", a],
    ]) {
      it(`rejects with a boxed error of kind ${kind}`, async () => {
        const [worker] = startReadyWorkers(1);
        const promise = call();

        worker.answer(0, {
          type: "raised",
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
      const [worker] = startReadyWorkers(1);
      const promise = call();

      worker.answer(0, {
        type: "errored",
        name: "TypeError",
        message: "my_message",
      });

      const error = await rejection(promise);

      assert.instanceOf(error, HologramRuntimeError);
      assert.equal(error.message, "TypeError: my_message");
    });

    it("rejects when the answer can't be read", async () => {
      const [worker] = startReadyWorkers(1);
      const promise = call();

      worker.answer(0, {type: "result", result: "["});

      assert.instanceOf(await rejection(promise), SyntaxError);
      assert.equal(WorkerPool.calls.size, 0);
    });

    it("rejects, posting nothing, when an argument can't be serialized", async () => {
      const [worker] = startReadyWorkers(1);

      const error = await rejection(
        WorkerPool.call(1, module, fun, Type.list([Symbol("my_symbol")])),
      );

      assert.instanceOf(error, HologramRuntimeError);

      assert.equal(
        error.message,
        'type "symbol" is not supported by the serializer',
      );

      assert.equal(WorkerPool.calls.size, 0);

      // Comes first, so there was nothing before it.
      WorkerPool.addScript(scriptA, false);
      const [first] = await receiveWork(worker, 1);
      assert.equal(first.kind, "load");
    });

    it("rejects when the slot isn't started", async () => {
      await assertNeverRan(call(2), "worker 2 isn't running");
    });

    it("rejects when the worker answers that it takes no calls any more", async () => {
      const [worker] = startReadyWorkers(1);
      const promise = call();
      assert.equal((await receiveWork(worker, 1))[0].type, "call");
      worker.answer(0, {type: "lost", reason: "my_reason"});

      await assertNeverRan(promise, "my_reason");
    });

    it("has retired a worker that failed by the time it rejects its lost call", async () => {
      const [worker] = startReadyWorkers(1);
      const promise = call();
      const stateAtRejection = promise.catch(() => Threads.slotStates.get(1));

      worker.fail();
      worker.answer(0, {type: "lost", reason: "my_reason"});

      assert.equal(await stateAtRejection, "retired");
      assert.isFalse(WorkerPool.isAvailable());
    });

    it("rejects the calls to an adopted slot, made before and after", async () => {
      const [worker] = startWorkers(1);
      const promises = [call(), call()];

      worker.raiseError();
      promises.push(call());

      for (const promise of promises) {
        await assertNeverRan(promise, STAND_IN_REASON);
      }

      assert.equal(WorkerPool.calls.size, 0);
    });

    it("leaves the calls of the other workers alone", async () => {
      const workers = startReadyWorkers(2);
      const promise = call(2);

      workers[0].fail();
      await waitUntilRetired(1);
      workers[1].answer(0, result(a));

      assert.deepStrictEqual(await promise, a);
    });
  });

  describe("isAvailable()", () => {
    it("is true before the first worker", () => {
      assert.isTrue(WorkerPool.isAvailable());
    });

    it("is true with a starting or a ready worker", () => {
      WorkerPool.maxSize = 1;

      const [worker] = startWorkers(1);
      assert.isTrue(WorkerPool.isAvailable());

      worker.getReady();
      assert.isTrue(WorkerPool.isAvailable());
    });

    it("is true as long as one worker is left after a failure", async () => {
      const workers = startReadyWorkers(2);

      workers[0].fail();
      await waitUntilRetired(1);
      assert.isTrue(WorkerPool.isAvailable());

      workers[1].fail();
      await waitUntilRetired(2);
      assert.isFalse(WorkerPool.isAvailable());
    });

    it("is false when the first worker couldn't be created", () => {
      globalThis.Worker = sinon.stub().throws(new TypeError("my_message"));
      WorkerPool.startWorker();

      assert.isFalse(WorkerPool.isAvailable());
    });

    it("is false when no slot is left, also after the failure is cleared", () => {
      WorkerPool.maxSize = 1;
      WorkerPool.addScript(scriptA, false);
      startWorkers(1)[0].fail([scriptA.digest]);

      WorkerPool.releaseScripts([scriptA.digest]);

      assert.deepStrictEqual(WorkerPool.failures, []);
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

    it("is at most 255, the highest slot", async () => {
      setNavigator({hardwareConcurrency: 256});

      const module =
        await import("../../../assets/js/erts/worker_pool.mjs?with-many-processors");

      assert.equal(module.default.maxSize, 255);
    });
  });

  describe("outdateScripts()", () => {
    const outdate = (outdated, forgotten = []) =>
      WorkerPool.outdateScripts({forgotten: forgotten, outdated: outdated});

    it("posts nothing for the outdated ones, and a later worker gets the scripts in order, marked", async () => {
      const workers = startReadyWorkers(2);
      const scriptC = {digest: "CCCCCCCC", path: "/hologram/chunk-CCCCCCCC.js"};

      WorkerPool.addScript(scriptA, false);
      outdate([scriptA.digest]);
      WorkerPool.addScript(scriptB, false);

      // One that the page has requested is outdated too, and the pool doesn't have it yet.
      outdate([scriptB.digest, "DDDDDDDD"]);
      WorkerPool.addScript(scriptC, false);

      for (const worker of [...workers]) {
        const bodies = await receiveWork(worker, 3);

        assert.deepStrictEqual(
          bodies.map(({kind, script}) => [kind, script.digest]),
          [
            ["load", scriptA.digest],
            ["load", scriptB.digest],
            ["load", scriptC.digest],
          ],
        );
      }

      WorkerPool.startWorker();

      assert.deepStrictEqual(created[2].posted[0].scripts, [
        {...scriptA, isOutdated: true},
        {...scriptB, isOutdated: true},
        {...scriptC, isOutdated: false},
      ]);
    });

    it("tells every worker to forget the forgotten scripts, and a later one doesn't load them", async () => {
      const [worker] = startReadyWorkers(1);
      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, false);

      outdate([], [scriptA.digest]);

      assert.deepStrictEqual((await receiveWork(worker, 3)).slice(2), [
        {type: "entry", kind: "forget", digests: [scriptA.digest]},
      ]);

      WorkerPool.startWorker();
      assert.deepStrictEqual(created[1].posted[0].scripts, [currentB]);
    });

    it("leaves a script that a live reload released ignored", () => {
      WorkerPool.addScript(scriptA, false);
      WorkerPool.releaseScripts([scriptA.digest]);
      outdate([scriptA.digest]);

      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptA, true);

      assert.deepStrictEqual(WorkerPool.scripts, []);
    });
  });

  describe("releaseScripts()", () => {
    it("keeps the scripts from a worker that starts later", () => {
      startReadyWorkers(1);
      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, false);

      // LiveReload keeps the digests in a set.
      WorkerPool.releaseScripts(new Set([scriptA.digest]));

      WorkerPool.startWorker();
      assert.deepStrictEqual(created[1].posted[0].scripts, [currentB]);
    });
  });

  it("shareRules() gives each worker a frame either in its snapshot or as an entry", async () => {
    const frame1 = {policy_digest: "1", rules: {}};
    const frame2 = {policy_digest: "2", rules: {}};
    const [worker1] = startReadyWorkers(1);

    WorkerPool.shareRules(frame1);
    const [, worker2] = startWorkers(1);
    WorkerPool.shareRules(frame2);
    worker2.getReady();

    const [entry1, entry2] = [frame1, frame2].map((frame) => ({
      type: "entry",
      kind: "rules",
      frame: frame,
    }));

    assert.deepStrictEqual(worker1.posted[0].sharedState.rules, []);
    assert.deepStrictEqual(await receiveWork(worker1, 2), [entry1, entry2]);

    assert.deepStrictEqual(worker2.posted[0].sharedState.rules, [frame1]);
    assert.deepStrictEqual(await receiveWork(worker2, 1), [entry2]);
  });

  describe("shareState()", () => {
    beforeEach(() => WorkerPool.shareState());

    const entries = (bodies) =>
      bodies.map(({kind, key, names, number}) => [number, kind, key ?? names]);

    // The page has an atom that isn't posted yet when the worker starts, which mustn't be posted only to
    // the workers before it.
    it("gives a new worker each change either in its snapshot or as an entry", async () => {
      const [worker1] = startReadyWorkers(1);

      OsEnv.put("NAME_1", "a");
      Type.atom("worker_pool_test_new_atom");
      const [, worker2] = startWorkers(1);
      OsEnv.put("NAME_2", "b");
      worker2.getReady();

      const {sharedState, threads} = worker2.posted[0];
      const {entryCounts} = threads;

      assert.deepStrictEqual(sharedState.atoms, ["worker_pool_test_new_atom"]);
      assert.deepStrictEqual(
        sharedState.changes.map(([kind, {key, value}]) => [kind, key, value]),
        [["env", "NAME_1", "a"]],
      );

      // The two states of slot 1 and the first change.
      assert.deepStrictEqual(entryCounts, new Map([[0, 3]]));

      const expected = [
        [4, "atoms", ["worker_pool_test_new_atom"]],
        [5, "slot", undefined],
        [6, "env", "NAME_2"],
        [7, "slot", undefined],
      ];

      assert.deepStrictEqual(entries(await receive(worker2, 4)), expected);
      assert.deepStrictEqual(
        entries(await receive(worker1, 7)).slice(3),
        expected,
      );
    });

    it("tells the workers of no atoms in a call's answer, which come from the worker", async () => {
      const [worker] = startReadyWorkers(1);
      const promise = call();
      const hook = sinon.spy(Type, "newAtomHook");

      worker.answer(0, {
        ...result(a),
        result: Serializer.serialize(a, "client").replace(
          /a(?=[^a]*$)/,
          "worker_pool_test_answer",
        ),
      });

      assert.equal((await promise).value, "worker_pool_test_answer");
      sinon.assert.notCalled(hook);
    });
  });

  it("the page applies the entries of a worker", async () => {
    const [worker] = startReadyWorkers(1);

    worker.post(0, {
      type: "entry",
      kind: "env",
      key: "NAME",
      value: "a",
      clock: 1,
      origin: 1,
      number: 1,
    });

    await waitUntil(() => OsEnv.get("NAME") === "a");
  });

  describe("startWorker()", () => {
    it("runs the page's runtime script and starts it with the page's values", () => {
      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, false);
      ERTS.keptTimeOffset = null;

      sinon.stub(Date, "now").returns(50_000);
      sinon.stub(performance, "now").returns(200);

      assert.equal(WorkerPool.startWorker(), 1);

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
          maxSize: 3,
          scripts: [currentA, currentB],
          sharedState: {atoms: [], changes: [], rules: []},
          slot: 1,
          threads: {
            clock: 0,
            entryCounts: new Map([[0, 2]]),
            processStatus: {live: new Set(), spawnCounts: new Map()},
            slotStates: new Map(),
            spawnCounts: new Map(),
          },
          timeOffset: ERTS.keptTimeOffset,
        },
      ]);
    });

    it("sends a clock origin that goes by the page's own clock, not by what other threads have sent", () => {
      sinon.stub(Date, "now").returns(50_000);
      sinon.stub(performance, "now").returns(200);
      ERTS.clockFloor = 230;

      WorkerPool.startWorker();

      assert.equal(created[0].posted[0].clockOrigin, 49_800);
    });

    it("sends the page's times with the ports, and nothing that goes by the OS clock", () => {
      const now = sinon.stub(performance, "now").returns(200);
      WorkerPool.startWorker();

      now.returns(300);
      ERTS.clockFloor = 330.5;
      ERTS.lastNowMicroseconds = 500n;
      created[0].getReady();

      const connect = created[0].posted[1];

      assert.equal(connect.type, "connect");
      assert.notProperty(connect, "clockOrigin");

      assert.deepStrictEqual(connect.times, {
        lastNow: 500n,
        now: 330.5,
        pageNow: 300,
      });
    });

    it("sends a clock origin that leaves the worker behind, not ahead, after a pause between reading the clocks", () => {
      // Each reading takes 10 ms.
      let elapsed = 0;
      sinon.stub(Date, "now").callsFake(() => 50_000 + (elapsed += 10));
      sinon.stub(performance, "now").callsFake(() => 200 + (elapsed += 10));

      WorkerPool.startWorker();

      assert.equal(created[0].posted[0].clockOrigin, 49_810);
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

      assert.deepStrictEqual(ids, [1, 2, 3, null]);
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
      assert.deepStrictEqual(slotStates(), {1: "starting", 2: "adopted"});
      assert.isFalse(worker.isTerminated);

      assertWarned(
        "Hologram: can't create a web worker, the app goes on without it: TypeError: my_message",
      );
    });
  });

  describe("startSlot()", () => {
    it("starts nothing when the slot is started already", () => {
      WorkerPool.startSlot(2);
      WorkerPool.startSlot(2);

      assert.lengthOf(created, 1);
      assert.deepStrictEqual(slotStates(), {2: "starting"});
    });

    it("is what a worker asks for with a start request", async () => {
      const [worker] = startReadyWorkers(1);

      worker.post(0, {type: "start", slot: 3});
      worker.post(0, {type: "start", slot: 3});
      worker.post(0, {type: "start", slot: 2});
      await waitUntil(() => created.length === 3);

      assert.deepStrictEqual(slotStates(), {
        1: "ready",
        2: "starting",
        3: "starting",
      });
    });

    it("puts the page's output devices in its process table first", () => {
      const installDevices = sinon.spy(Scheduler, "installDevices");
      const snapshot = sinon.spy(Threads, "snapshot");

      WorkerPool.startSlot(2);

      sinon.assert.callOrder(installDevices, snapshot);
      assert.isTrue(Scheduler.processTable.has(1));
    });

    it("adopts the slot at once after a failure", async () => {
      startReadyWorkers(1)[0].fail();
      await waitUntilRetired(1);
      WorkerPool.startSlot(2);

      assert.lengthOf(created, 1);
      assert.deepStrictEqual(slotStates(), {1: "retired", 2: "adopted"});
      assertWarned(LOST_WARNING);
    });
  });

  describe("a spawn from the page", () => {
    const entry = {
      type: "apply",
      module: Type.atom("erlang"),
      name: Type.atom("self"),
      args: Type.list(),
    };

    beforeEach(() => {
      Threads.handlers = {spawn: Threads.remoteProcesses.handleSpawn};
      Threads.nextSpawnSlot = 2;
    });

    it("starts an unstarted slot, whose worker gets the process", async () => {
      Scheduler.spawnDescribed(entry);

      assert.deepStrictEqual(slotStates(), {2: "starting"});

      created[0].getReady();
      const [body] = await receiveWork(created[0], 1);

      assert.strictEqual(body.type, "spawn");
    });

    it("runs on the page when the slot is adopted", async () => {
      const pid = Scheduler.spawnDescribed(entry);
      created[0].raiseError();

      const startDescribed = sinon.spy(Scheduler, "startDescribed");
      await waitUntil(() => startDescribed.called);
      const process = startDescribed.firstCall.returnValue;
      await waitUntil(() => process.status === "done");

      assert.deepStrictEqual(process.result, pid);
    });
  });

  it("a spawn from an adopted slot can go to an unstarted one", async () => {
    Threads.handlers = {spawn: Threads.remoteProcesses.handleSpawn};
    startWorkers(1)[0].raiseError();

    const entry = {
      type: "apply",
      module: Type.atom("erlang"),
      name: Type.atom("self"),
      args: Type.list(),
    };

    let pid;

    // Makes the process live on the adopted slot.
    const actingSlot = sinon.stub(Threads, "actingSlot").get(() => 1);

    Scheduler.spawn((stack) => {
      Threads.nextSpawnSlot = 2;
      pid = Scheduler.spawnDescribed(entry);

      return stack.pop();
    }, []);

    actingSlot.restore();

    const startDescribed = sinon.spy(Scheduler, "startDescribed");
    await waitUntil(() => startDescribed.called);

    // The failed worker keeps others from starting, so the page stands in for the slot too.
    assert.deepStrictEqual(slotStates(), {1: "adopted", 2: "adopted"});
    assert.deepStrictEqual(startDescribed.firstCall.returnValue.pid, pid);

    assert.strictEqual(
      startDescribed.firstCall.returnValue.id,
      ProcessNumber.encode(1, 2, 3),
    );
  });

  describe("channels", () => {
    it("go from a ready worker to every other slot, also to an unstarted one", () => {
      const [worker] = startReadyWorkers(1);

      assert.deepStrictEqual(
        [...worker.ports.keys()].sort((left, right) => left - right),
        [0, 2, 3],
      );
    });

    it("keep what was sent to a slow worker, in order", async () => {
      const [worker] = startWorkers(1);
      const spawn = (name) => ({type: "spawn", name: name});

      Threads.post(1, spawn("a"));
      Threads.post(1, spawn("b"));
      await waitForEventLoop();

      worker.getReady();
      Threads.post(1, spawn("c"));

      const work = await receiveWork(worker, 3);

      assert.deepStrictEqual(
        work.map(({name}) => name),
        ["a", "b", "c"],
      );
    });

    it("keep what a worker sent to an unstarted slot until that one is ready", async () => {
      const [worker1] = startReadyWorkers(1);
      worker1.post(2, {type: "message", name: "a"});
      await waitForEventLoop();

      const [, worker2] = startWorkers(1);
      await waitForEventLoop();
      worker2.getReady();

      assert.deepStrictEqual(await receive(worker2, 1, 1), [
        {type: "message", name: "a"},
      ]);
    });

    it("join two slots that start at the same time, whichever is ready first", async () => {
      const [worker1, worker2] = startWorkers(2);

      worker2.getReady();
      worker2.post(1, {type: "message", name: "a"});
      await waitForEventLoop();

      worker1.getReady();
      worker1.post(2, {type: "message", name: "b"});

      assert.deepStrictEqual(await receive(worker1, 1, 2), [
        {type: "message", name: "a"},
      ]);

      assert.deepStrictEqual(await receive(worker2, 1, 1), [
        {type: "message", name: "b"},
      ]);
    });

    it("are made once for each pair of slots", () => {
      const connect = sinon.spy(Threads, "connect");
      const channelCount = sinon.spy(globalThis, "MessageChannel");

      const [worker1, worker2, worker3] = startWorkers(3);
      worker2.getReady();
      worker1.raiseError();
      worker3.getReady();

      // Of the slots 0 to 3.
      sinon.assert.callCount(channelCount, 6);

      const pagePairs = connect.args.map(([slot, peerSlot]) =>
        ProcessNumber.slotPair(peerSlot, slot),
      );

      // Slot 0 has 3 peers, and so has the adopted slot 1.
      assert.lengthOf(pagePairs, 6);
      assert.equal(new Set(pagePairs).size, 6);
      assert.equal(WorkerPool.heldPorts.size, 0);
    });

    it("tell the workers about each new state of a slot, after what their snapshot has", async () => {
      const [worker1] = startReadyWorkers(1);
      const [, worker2] = startWorkers(1);
      worker2.getReady();
      worker1.fail();

      const states = (bodies) => bodies.map(({slot, state}) => [slot, state]);

      assert.deepStrictEqual(states(await receive(worker1, 5)), [
        [1, "starting"],
        [1, "ready"],
        [2, "starting"],
        [2, "ready"],
        [1, "retired"],
      ]);

      const {entryCounts, slotStates} = worker2.posted[0].threads;
      const entries = await receive(worker2, 3);

      assert.deepStrictEqual(entryCounts, new Map([[0, 2]]));
      assert.deepStrictEqual(slotStates, new Map([[1, "ready"]]));

      assert.deepStrictEqual(
        entries.map(({number}) => number),
        [3, 4, 5],
      );

      assert.deepStrictEqual(states(entries), [
        [2, "starting"],
        [2, "ready"],
        [1, "retired"],
      ]);
    });
  });

  describe("updateAssetPaths()", () => {
    it("sends the registry's manifest to every worker", async () => {
      const workers = startReadyWorkers(2);
      const newManifest = {"assets/app.css": "/assets/b.css"};
      AssetPathRegistry.populate(newManifest);

      WorkerPool.updateAssetPaths();

      for (const worker of workers) {
        assert.deepStrictEqual(await receiveWork(worker, 1), [
          {type: "entry", kind: "assets", assetManifest: newManifest},
        ]);
      }
    });
  });

  describe("a slot", () => {
    it("is starting until its worker says it's ready", () => {
      const [worker] = startWorkers(1);
      assert.deepStrictEqual(slotStates(), {1: "starting"});

      worker.getReady();
      assert.deepStrictEqual(slotStates(), {1: "ready"});
    });

    describe("is adopted, with nothing lost", () => {
      // Each makes the start of slot 2 fail, and returns the lines in the console.
      const failures = {
        "after an error of the starting worker": () => {
          WorkerPool.startSlot(2);
          created[1].raiseError();

          return [
            `Hologram: lost a web worker, the app goes on without it: ${START_ERROR}: my_message`,
          ];
        },

        "after an error without a message, like for a blocked script": () => {
          WorkerPool.startSlot(2);
          created[1].raiseError("");

          return [
            `Hologram: lost a web worker, the app goes on without it: ${START_ERROR}`,
          ];
        },

        "when the starting worker can't load a script": () => {
          WorkerPool.startSlot(2);
          created[1].fail();

          return [LOST_WARNING];
        },

        "when the starting worker isn't ready in time": () => {
          const clock = useFakeTimers();
          WorkerPool.startSlot(2);
          clock.tick(10_001);
          clock.restore();

          return [LIMIT_WARNING];
        },

        "when the worker can't be created": () => {
          globalThis.Worker = sinon.stub().throws(new TypeError("my_message"));
          WorkerPool.startSlot(2);

          return [
            "Hologram: can't create a web worker, the app goes on without it: TypeError: my_message",
          ];
        },

        "when another worker has failed before": () => {
          WorkerPool.failures.push([]);
          WorkerPool.startSlot(2);

          return [];
        },
      };

      for (const [name, fail] of Object.entries(failures)) {
        it(name, async () => {
          const [worker1] = startReadyWorkers(1);
          const spawnsOnPage = collectOnPage("spawn");
          const spawn = (name) => ({type: "spawn", name: name});

          worker1.post(2, spawn("a"));
          worker1.post(2, spawn("b"));
          await waitForEventLoop();

          const warnings = fail();
          worker1.post(2, spawn("c"));

          assert.deepStrictEqual(await spawnsOnPage(3), [
            [2, 1, "a"],
            [2, 1, "b"],
            [2, 1, "c"],
          ]);

          Threads.post(2, spawn("d"));
          assert.deepStrictEqual((await spawnsOnPage(4))[3], [2, 0, "d"]);

          assert.deepStrictEqual(slotStates(), {1: "ready", 2: "adopted"});
          assert.lengthOf(WorkerPool.failures, 1);
          assert.isTrue(created[1]?.isTerminated ?? true);
          assert.isFalse(WorkerPool.workers.has(2));
          assertWarned(...warnings);
        });
      }
    });

    it("gets what the page sent while its worker was starting when it's adopted", async () => {
      const [worker] = startWorkers(1);
      const spawnsOnPage = collectOnPage("spawn");

      WorkerPool.addScript(scriptA, false);
      Threads.post(1, {type: "spawn", name: "a"});
      worker.raiseError();

      assert.deepStrictEqual(await spawnsOnPage(1), [[1, 0, "a"]]);
    });

    it("has a channel to a slot that starts after it was adopted", async () => {
      WorkerPool.addScript(scriptA, false);
      startWorkers(1)[0].fail([scriptA.digest]);
      WorkerPool.releaseScripts([scriptA.digest]);

      const messagesOnPage = collectOnPage("message");
      WorkerPool.startSlot(2);
      created[1].getReady();
      created[1].post(1, {type: "message", name: "a"});

      assert.deepStrictEqual(await messagesOnPage(1), [[1, 2, "a"]]);
    });

    it("talks to another adopted slot over their channel", async () => {
      startWorkers(1)[0].raiseError();
      WorkerPool.startSlot(2);

      const messagesOnPage = collectOnPage("message");

      Threads.handlers.spawn = (_body, _peerSlot, slot) =>
        Threads.post(2, {type: "message", name: "a"}, slot);

      Threads.post(1, {type: "spawn"});

      assert.deepStrictEqual(await messagesOnPage(1), [[2, 1, "a"]]);
    });

    it("ignores what its terminated worker had sent", () => {
      const [worker] = startWorkers(1);
      worker.raiseError();

      worker.raiseError();
      worker.getReady();
      worker.fail();

      assert.deepStrictEqual(slotStates(), {1: "adopted"});
      assert.lengthOf(WorkerPool.failures, 1);
      assert.lengthOf(console.warn.args, 1);
    });

    it("stays ready on an error of its worker", () => {
      const [worker] = startReadyWorkers(1);
      worker.raiseError();

      assert.deepStrictEqual(slotStates(), {1: "ready"});
      assert.isFalse(worker.isTerminated);
      assert.deepStrictEqual(WorkerPool.failures, []);
      assertWarned();
    });

    it("is retired when its ready worker can't load a script, and keeps its worker", async () => {
      WorkerPool.addScript(scriptA, false);

      const [worker] = startReadyWorkers(1);
      worker.fail([scriptA.digest]);
      await waitUntilRetired(1);

      assert.deepStrictEqual(slotStates(), {1: "retired"});
      assert.isFalse(worker.isTerminated);
      assert.deepStrictEqual(WorkerPool.failures, [[scriptA.digest]]);
      assertWarned(LOST_WARNING);

      WorkerPool.addScript(scriptB, false);

      assert.deepStrictEqual(await receiveWork(worker, 1), [
        {type: "entry", kind: "load", script: currentB},
      ]);

      worker.fail([scriptB.digest]);
      await waitUntil(() => WorkerPool.failures.length === 2);

      assert.deepStrictEqual(slotStates(), {1: "retired"});
    });
  });

  describe("the time limit of a start", () => {
    let clock;

    beforeEach(() => {
      clock = useFakeTimers();
    });

    it("counts from the start of each worker", () => {
      const [worker1] = startWorkers(1);
      clock.tick(6_000);
      const [, worker2, worker3] = startWorkers(2);
      worker3.getReady();

      clock.tick(3_999);
      assert.deepStrictEqual(slotStates(), {
        1: "starting",
        2: "starting",
        3: "ready",
      });

      clock.tick(2);
      assert.deepStrictEqual(slotStates(), {
        1: "adopted",
        2: "starting",
        3: "ready",
      });

      worker2.getReady();
      clock.tick(60_000);

      assert.deepStrictEqual(slotStates(), {
        1: "adopted",
        2: "ready",
        3: "ready",
      });

      assert.isTrue(worker1.isTerminated);
      assert.isFalse(worker2.isTerminated);
      assertWarned(LIMIT_WARNING);
    });

    it("lets no other worker start once it has passed, also after scripts are released", () => {
      WorkerPool.addScript(scriptA);
      startWorkers(1);
      clock.tick(10_001);

      WorkerPool.releaseScripts([scriptA.digest]);

      assert.isFalse(WorkerPool.isAvailable());
      assert.isNull(WorkerPool.startWorker());
      assert.lengthOf(created, 1);
    });

    it("leaves a worker alone that says it's ready in time", () => {
      const [worker] = startWorkers(1);
      clock.tick(9_999);
      worker.getReady();

      assert.equal(clock.countTimers(), 0);
      assert.deepStrictEqual(slotStates(), {1: "ready"});
    });

    it("has no effect after an error", () => {
      startWorkers(1)[0].raiseError();

      assert.equal(clock.countTimers(), 0);
      assert.deepStrictEqual(slotStates(), {1: "adopted"});
      assert.lengthOf(WorkerPool.failures, 1);
    });

    it("lets a message that was queued when it passed be handled first", () => {
      const [worker] = startWorkers(1);
      clock.tick(10_000);
      assert.deepStrictEqual(slotStates(), {1: "starting"});

      worker.getReady();

      assert.equal(clock.countTimers(), 0);
      assert.deepStrictEqual(slotStates(), {1: "ready"});
      assert.isFalse(worker.isTerminated);
      assertWarned();
    });

    it("leaves the slot adopted when the worker says it's ready too late", () => {
      const [worker] = startWorkers(1);
      clock.tick(10_001);
      worker.getReady();

      assert.deepStrictEqual(slotStates(), {1: "adopted"});
      assert.isTrue(worker.isTerminated);

      // No connect message.
      assert.lengthOf(worker.posted, 1);
    });
  });

  describe("after a failure over a script, the unstarted slots", () => {
    beforeEach(() => {
      WorkerPool.addScript(scriptA, false);
      WorkerPool.addScript(scriptB, false);
    });

    const assertStartsAgain = () => {
      assert.isTrue(WorkerPool.isAvailable());
      assert.equal(WorkerPool.startWorker(), 2);
      assert.deepStrictEqual(created[1].posted[0].scripts, [currentB]);
    };

    const assertStartsNoMore = () => {
      assert.isFalse(WorkerPool.isAvailable());
      assert.isNull(WorkerPool.startWorker());
    };

    it("can start once the script is released", () => {
      startWorkers(1)[0].fail([scriptA.digest, scriptB.digest]);
      assertStartsNoMore();

      WorkerPool.releaseScripts([scriptA.digest]);
      assertStartsAgain();
    });

    it("can start when the script was released before the failure", () => {
      const [worker] = startWorkers(1);
      WorkerPool.releaseScripts([scriptA.digest]);
      worker.fail([scriptA.digest, scriptB.digest]);

      assert.isTrue(worker.isTerminated);
      assertWarned();
      assertStartsAgain();
    });

    it("can start once the script is outdated", () => {
      startWorkers(1)[0].fail([scriptA.digest, scriptB.digest]);
      assertStartsNoMore();

      WorkerPool.outdateScripts({forgotten: [], outdated: [scriptA.digest]});

      assert.deepStrictEqual(WorkerPool.failures, []);
      assert.equal(WorkerPool.startWorker(), 2);
    });

    it("can start when the script was outdated or forgotten before the failure", () => {
      const workers = startWorkers(2);

      WorkerPool.outdateScripts({
        forgotten: [scriptB.digest],
        outdated: [scriptA.digest],
      });

      workers[0].fail([scriptA.digest]);
      workers[1].fail([scriptB.digest]);

      assertWarned();
      assert.equal(WorkerPool.startWorker(), 3);
    });

    it("can't start when the page defined the outdated script again before the failure", () => {
      const [worker] = startWorkers(1);

      WorkerPool.outdateScripts({forgotten: [], outdated: [scriptA.digest]});
      WorkerPool.addScript(scriptA, false);
      worker.fail([scriptA.digest]);

      assertStartsNoMore();
    });

    it("can't start when another script is released, before or after", () => {
      const [worker] = startWorkers(1);

      WorkerPool.releaseScripts(["CCCCCCCC"]);
      worker.fail([scriptA.digest]);
      assertStartsNoMore();

      WorkerPool.releaseScripts([scriptB.digest]);
      assertStartsNoMore();
    });

    it("can't start while another worker's failure still counts", () => {
      const workers = startWorkers(2);
      workers[0].fail([scriptA.digest]);
      workers[1].fail([scriptB.digest]);

      WorkerPool.releaseScripts([scriptA.digest]);
      assertStartsNoMore();

      WorkerPool.releaseScripts([scriptB.digest]);
      assert.equal(WorkerPool.startWorker(), 3);
    });

    it("can't start after a failure without digests", () => {
      startWorkers(1)[0].fail();

      WorkerPool.releaseScripts([scriptA.digest, scriptB.digest]);
      assertStartsNoMore();
    });

    it("can't start after an error of a starting worker", () => {
      startWorkers(1)[0].raiseError();

      WorkerPool.releaseScripts([scriptA.digest, scriptB.digest]);
      assertStartsNoMore();
    });
  });
});
