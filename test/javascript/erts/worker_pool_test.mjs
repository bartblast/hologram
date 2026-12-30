/* eslint-disable hologram/no-term-field-access -- the messages, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "../support/helpers.mjs";

import AssetPathRegistry from "../../../assets/js/asset_path_registry.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import TrustedTypes from "../../../assets/js/trusted_types.mjs";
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

  // Statics and globals that the pool or a test sets, all of them shared with the other test files.
  const SAVED = [
    [AssetPathRegistry, ["entries", "manifest"]],
    [ERTS, ["keptTimeOffset"]],
    [TrustedTypes, ["cachedPolicy"]],
    [
      WorkerPool,
      [
        "failures",
        "maxSize",
        "nextId",
        "releasedDigests",
        "scripts",
        "workers",
      ],
    ],
    [globalThis, ["Worker"]],
    [globalThis.Hologram, ["assetManifest"]],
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

    fail(digests = []) {
      this.send({
        type: "failed",
        digests: digests,
        reason: "my_reason",
        startedCalls: [],
      });
    }

    raiseError() {
      this.listeners.error({message: "my_message"});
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
    WorkerPool.nextId = 0;
    WorkerPool.releasedDigests = new Set();
    WorkerPool.scripts = [];
    WorkerPool.workers = new Map();

    globalThis.Worker = FakeWorker;
    globalThis.Hologram.assetManifest = assetManifest;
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

      assert.equal(WorkerPool.startWorker(), 0);

      const [worker] = created;
      assert.equal(worker.url, RUNTIME_PATH);

      assert.typeOf(ERTS.keptTimeOffset, "bigint");

      assert.deepStrictEqual(worker.posted, [
        {
          type: "start",
          assetManifest: assetManifest,
          clientCreation: NodeTable.clientCreation,
          localTermHashSeed: ERTS.localTermHashSeed,
          scripts: [scriptA, scriptB],
          timeOffset: ERTS.keptTimeOffset,
          timeOrigin: performance.timeOrigin,
        },
      ]);
    });

    it("sends an up-to-date time offset", () => {
      ERTS.keptTimeOffset = 0n;
      WorkerPool.startWorker();

      assert.notEqual(ERTS.keptTimeOffset, 0n);
      assert.equal(created[0].posted[0].timeOffset, ERTS.keptTimeOffset);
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
    });

    it("stay on an error when ready", () => {
      const [worker] = startWorkers(1);
      worker.send({type: "ready"});
      worker.raiseError();

      assert.isFalse(worker.isTerminated);
      assert.isTrue(WorkerPool.workers.has(0));
      assert.deepStrictEqual(WorkerPool.failures, []);
    });

    for (const state of ["starting", "ready"]) {
      it(`are lost when they fail while ${state}`, () => {
        const [worker] = startWorkers(1);

        if (state === "ready") {
          worker.send({type: "ready"});
        }

        worker.fail();

        assertLost(0);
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

    it("are ignored after they're lost", () => {
      const [worker] = startWorkers(1);
      worker.fail();

      worker.raiseError();
      worker.send({type: "ready"});
      worker.fail();

      assert.equal(WorkerPool.workers.size, 0);
    });
  });
});
