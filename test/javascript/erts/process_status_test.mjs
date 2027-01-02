/* eslint-disable hologram/no-term-field-access -- the envelopes, not terms */

"use strict";

import {assert, defineRuntimeGlobals, sinon} from "../support/helpers.mjs";

import Deserializer from "../../../assets/js/deserializer.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import ProcessNumber from "../../../assets/js/erts/process_number.mjs";
import ProcessStatus from "../../../assets/js/erts/process_status.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";
import WorkerRuntime from "../../../assets/js/erts/worker_runtime.mjs";

defineRuntimeGlobals();

const INTERVAL = 16;

describe("ProcessStatus", () => {
  const originalHandlers = Threads.handlers;
  const originalScheduler = ERTS.scheduler;
  const originalWorkerPool = ERTS.workerPool;

  const killAtom = Type.atom("kill");

  // Only setTimeout and clearTimeout are faked, so the channels go on.
  let clock;

  let ports;

  const waitUntil = async (condition) => {
    while (!condition()) {
      await new Promise((resolve) => setImmediate(resolve));
    }
  };

  // Makes this thread the one with the slot, which has only what snapshot tells.
  const becomeThread = (slot, snapshot = null) => {
    Scheduler.reset();
    Threads.reset();
    Threads.ownSlot = slot;

    if (snapshot !== null) {
      Threads.restore(snapshot);
    }
  };

  // Connects a slot of this thread with a started one, which the test plays.
  const connectPeer = (peerSlot, slot = Threads.ownSlot) => {
    const {port1, port2} = new MessageChannel();
    const received = [];
    let handledCount = 0;
    let sentCount = 0;

    ports.push(port1, port2);
    port2.onmessage = ({data}) => received.push(data);

    if (peerSlot !== 0) {
      Threads.slotStates.set(peerSlot, "ready");
    }

    Threads.connect(slot, peerSlot, port1);

    const listener = port1.onmessage;

    port1.onmessage = (event) => {
      listener(event);
      ++handledCount;
    };

    return {
      received: received,

      // Returns all the envelopes that were posted to the peer so far.
      sent: async () => {
        Threads.post(peerSlot, {type: "marker"}, slot);

        const isMarker = ({body}) => body.type === "marker";
        await waitUntil(() => received.some(isMarker));

        received.splice(received.findIndex(isMarker), 1);

        return received;
      },

      // Posts the envelopes to this thread. Returns once they have arrived, and were handled if they don't have
      // to wait.
      send: async (envelopes) => {
        envelopes.forEach((envelope) => port2.postMessage(envelope));
        sentCount += envelopes.length;
        await waitUntil(() => handledCount >= sentCount);
      },
    };
  };

  // Makes the page stand in for the slot.
  const adoptSlot = (slot) => {
    const {port1, port2} = new MessageChannel();
    ports.push(port1, port2);

    Threads.slotStates.set(slot, "adopted");
    Threads.connect(0, slot, port1);
    Threads.connect(slot, 0, port2);
  };

  const envelope = (body, entries = [], spawns = []) => ({
    body: body,
    clock: 0,
    knows: {entries: entries, spawns: spawns},
    now: 0,
  });

  const statusEntry = (origin, number, fields) => ({
    type: "entry",
    kind: "status",
    origin: origin,
    number: number,
    started: [],
    ended: [],
    spawnCounts: [],
    ...fields,
  });

  const actingFor = (slot, fun) => {
    const stub = sinon.stub(Threads, "actingSlot").get(() => slot);

    try {
      return fun();
    } finally {
      stub.restore();
    }
  };

  // Starts a process of this thread that lives on the slot and waits.
  const startOn = (slot) => {
    const process = actingFor(slot, () =>
      Scheduler.spawn(() => Scheduler.pause((stack) => stack.pop()), []),
    );

    Scheduler.run();

    return process;
  };

  const end = (process) => {
    Scheduler.exitSignal(ERTS.INIT_PID, process, killAtom, "exit");
    Scheduler.run();
  };

  const spawnOn = (slot) => {
    Threads.nextSpawnSlot = slot;
    return Scheduler.spawnDescribed({
      type: "apply",
      module: Type.atom("erlang"),
      name: Type.atom("self"),
      args: Type.list(),
    });
  };

  const pidOf = (spawnerSlot, homeSlot, index) =>
    Scheduler.pidFor(ProcessNumber.encode(spawnerSlot, homeSlot, index));

  const isAlive = (pid) => Type.isTrue(Erlang["is_process_alive/1"](pid));

  const statusEntries = (envelopes) =>
    envelopes
      .map(({body}) => body)
      .filter(({kind}) => kind === "status")
      .map(({ended, spawnCounts, started}) => ({ended, spawnCounts, started}));

  const pair = ProcessNumber.slotPair;

  beforeEach(() => {
    clock = sinon.useFakeTimers({toFake: ["clearTimeout", "setTimeout"]});
    ports = [];

    Scheduler.reset();
    Threads.reset();

    Threads.handlers = {
      ...originalHandlers,
      down: sinon.spy(),
      marker: () => {},
      told: sinon.spy(),
    };

    ERTS.scheduler = Scheduler;
    ERTS.threads = Threads;
  });

  afterEach(() => {
    sinon.restore();
    ports.forEach((port) => port.close());

    Scheduler.reset();
    Threads.reset();

    Threads.handlers = originalHandlers;
    ERTS.clockFloor = 0;
    ERTS.clockOffset = 0;
    ERTS.scheduler = originalScheduler;
    ERTS.threads = null;
    ERTS.workerPool = originalWorkerPool;
  });

  describe("reports", () => {
    it("go out 16 ms after the first change, with all the changes until then", async () => {
      const peer = connectPeer(1);

      const process1 = startOn(0);
      clock.tick(INTERVAL - 1);
      const process2 = startOn(0);

      assert.deepStrictEqual(statusEntries(await peer.sent()), []);

      clock.tick(1);

      assert.deepStrictEqual(statusEntries(await peer.sent()), [
        {
          started: [process1.id, process2.id],
          ended: [],
          spawnCounts: [[pair(0, 0), 2]],
        },
      ]);
    });

    it("have only what changed since the last one", async () => {
      const peer = connectPeer(1);

      const process1 = startOn(0);
      clock.tick(INTERVAL);
      const process2 = startOn(0);
      clock.tick(INTERVAL);
      end(process1);
      clock.tick(INTERVAL);

      assert.deepStrictEqual(statusEntries(await peer.sent()).slice(1), [
        {
          started: [process2.id],
          ended: [],
          spawnCounts: [[pair(0, 0), 2]],
        },
        {started: [], ended: [process1.id], spawnCounts: []},
      ]);
    });

    it("tell only the count of a process that started and ended since the last one", async () => {
      const peer = connectPeer(1);

      end(startOn(0));
      clock.tick(INTERVAL);

      assert.deepStrictEqual(statusEntries(await peer.sent()), [
        {started: [], ended: [], spawnCounts: [[pair(0, 0), 1]]},
      ]);
    });

    it("aren't sent when nothing changed", async () => {
      const peer = connectPeer(1);

      startOn(0);
      clock.tick(INTERVAL);

      assert.strictEqual(clock.countTimers(), 0);

      ProcessStatus.report();
      ProcessStatus.reportEnds();
      Threads.post(1, {type: "told"});
      clock.tick(10 * INTERVAL);

      assert.lengthOf(statusEntries(await peer.sent()), 1);
    });

    it("go before anything else once a process has ended, and not when one has only started", async () => {
      const peer = connectPeer(1);

      const process = startOn(0);
      Threads.post(1, {type: "told"});
      end(process);
      Threads.post(1, {type: "told"});
      Threads.post(1, {type: "told"});

      assert.deepStrictEqual(
        (await peer.sent()).map(({body}) => body.type),
        ["told", "entry", "told", "told"],
      );

      assert.strictEqual(clock.countTimers(), 0);
    });

    it("go before the answer of a worker's call, which has the count of the spawns too", async () => {
      sinon.stub(globalThis, "addEventListener");
      becomeThread(1);
      WorkerRuntime.run(null);
      const page = connectPeer(0);

      Threads.handlers.call({
        id: 1,
        call: Serializer.serialize(
          Type.tuple([Type.atom("erlang"), Type.atom("self"), Type.list()]),
          "client",
        ),
      });

      await waitUntil(() => page.received.length >= 2);

      const [{body: report, knows}, {body: answer}] = page.received;

      assert.strictEqual(report.kind, "status");
      assert.deepStrictEqual(report.spawnCounts, [[pair(1, 1), 1]]);
      assert.deepStrictEqual(knows.spawns, [[pair(1, 1), 1]]);
      assert.strictEqual(answer.type, "callAnswer");

      assert.deepStrictEqual(
        Deserializer.deserialize(answer.answer.result),
        pidOf(1, 1, 3),
      );
    });

    it("go before another entry, which gets the number after theirs", async () => {
      const peer = connectPeer(1);

      end(startOn(0));
      Threads.postEntry({kind: "my_kind"});

      assert.deepStrictEqual(
        (await peer.sent()).map(({body}) => [body.kind, body.number]),
        [
          ["status", 1],
          ["my_kind", 2],
        ],
      );
    });

    it("tell the count of the spawns that have arrived from another slot", async () => {
      // The worker, which makes the spawn.
      becomeThread(1);
      const worker = connectPeer(0);
      spawnOn(0);
      const envelopes = [...(await worker.sent())];

      becomeThread(0);
      const page = connectPeer(1);
      await page.send(envelopes);
      Scheduler.run();
      clock.tick(INTERVAL);

      assert.deepStrictEqual(statusEntries(await page.sent()), [
        {started: [], ended: [], spawnCounts: [[pair(1, 0), 1]]},
      ]);
    });

    it("of a worker wait until it has its channels", async () => {
      becomeThread(1);
      const process = startOn(1);

      assert.strictEqual(clock.countTimers(), 0);

      const page = connectPeer(0);
      clock.tick(INTERVAL);

      assert.deepStrictEqual(statusEntries(await page.sent()), [
        {
          started: [process.id],
          ended: [],
          spawnCounts: [[pair(1, 1), 1]],
        },
      ]);
    });
  });

  describe("isAlive()", () => {
    it("is true for a process that its home has reported, until it reports the end", async () => {
      const peer = connectPeer(1);
      const number = ProcessNumber.encode(1, 1, 3);
      const pid = Scheduler.pidFor(number);

      assert.isFalse(isAlive(pid));

      await peer.send([
        envelope(
          statusEntry(1, 1, {
            started: [number],
            spawnCounts: [[pair(1, 1), 1]],
          }),
        ),
      ]);

      assert.isTrue(isAlive(pid));

      await peer.send([envelope(statusEntry(1, 2, {ended: [number]}))]);

      assert.isFalse(isAlive(pid));
    });

    it("is true for a process that this thread has just spawned on another slot", async () => {
      const peer = connectPeer(1);
      const pid = spawnOn(1);

      assert.isTrue(isAlive(pid));
      assert.isFalse(isAlive(pidOf(0, 1, 4)));

      // It has ended before the report.
      await peer.send([
        envelope(statusEntry(1, 1, {spawnCounts: [[pair(0, 1), 1]]})),
      ]);

      assert.isFalse(isAlive(pid));
    });

    it("is true for a process whose start isn't reported yet, and that an envelope tells of", async () => {
      const peer = connectPeer(1);

      await peer.send([
        envelope(
          {type: "told"},
          [],
          [
            [pair(1, 1), 2],
            [pair(2, 1), 1],
          ],
        ),
      ]);

      assert.isTrue(isAlive(pidOf(1, 1, 3)));
      assert.isTrue(isAlive(pidOf(1, 1, 4)));
      assert.isFalse(isAlive(pidOf(1, 1, 5)));
      assert.isTrue(isAlive(pidOf(2, 1, 3)));
      assert.isFalse(isAlive(pidOf(2, 1, 4)));
    });

    it("tells of the spawns that a slot has made itself along with what it posts", async () => {
      becomeThread(1);
      const worker = connectPeer(0);
      const {pid} = startOn(1);
      Threads.post(0, {type: "told"});
      const envelopes = [...(await worker.sent())];

      assert.deepStrictEqual(statusEntries(envelopes), []);

      becomeThread(0);
      const page = connectPeer(1);
      assert.isFalse(isAlive(pid));
      await page.send(envelopes);

      sinon.assert.calledOnce(Threads.handlers.told);
      assert.isTrue(isAlive(pid));
    });

    it("is false for a PID that was never spawned", () => {
      connectPeer(1);
      startOn(0);

      assert.isFalse(isAlive(pidOf(1, 1, 3)));
      assert.isFalse(isAlive(pidOf(0, 1, 999)));

      // No process has the slot.
      assert.isFalse(isAlive(pidOf(9, 9, 0)));
      assert.isFalse(isAlive(pidOf(9, 9, 3)));
    });

    it("is true for the root processes and the page's devices, and false for the other low numbers", () => {
      becomeThread(1);
      connectPeer(0);
      connectPeer(2);

      for (const index of [0, 1, 2]) {
        assert.isTrue(isAlive(pidOf(0, 0, index)));
      }

      assert.isTrue(isAlive(pidOf(2, 2, 0)));
      assert.isFalse(isAlive(pidOf(2, 2, 1)));
      assert.isFalse(isAlive(pidOf(0, 2, 0)));
    });

    it("counts indexes past 28 bits", async () => {
      const peer = connectPeer(1);

      await peer.send([
        envelope({type: "told"}, [], [[pair(1, 1), ProcessNumber.ID_LIMIT]]),
        envelope(
          statusEntry(1, 1, {
            spawnCounts: [[pair(1, 1), ProcessNumber.ID_LIMIT - 1]],
          }),
        ),
      ]);

      const last = ProcessNumber.ID_LIMIT + 2;

      assert.isFalse(isAlive(pidOf(1, 1, last - 1)));
      assert.isTrue(isAlive(pidOf(1, 1, last)));
      assert.isFalse(isAlive(pidOf(1, 1, last + 1)));
    });
  });

  describe("after an end", () => {
    it("the report is there before what a third thread that saw the DOWN sends", async () => {
      // The worker 1, whose process ends and that tells the worker 2.
      becomeThread(1);
      const toPage = connectPeer(0);
      const toWorker2 = connectPeer(2);

      const process = startOn(1);
      clock.tick(INTERVAL);
      const startEnvelopes = [...(await toPage.sent())];

      end(process);
      Threads.post(2, {type: "down"});

      const pageEnvelopes = (await toPage.sent()).slice(startEnvelopes.length);
      const worker2Envelopes = [...(await toWorker2.sent())];

      // The worker 2, which tells the page.
      becomeThread(2);
      const fromWorker1 = connectPeer(1);
      const worker2ToPage = connectPeer(0);

      Threads.handlers.down = () => {
        assert.isFalse(isAlive(process.pid));
        Threads.post(0, {type: "told"});
      };

      await fromWorker1.send(worker2Envelopes);
      const toldEnvelopes = [...(await worker2ToPage.sent())];

      assert.deepStrictEqual(
        toldEnvelopes.map(({body}) => body.type),
        ["told"],
      );

      // The page, which gets the two in the wrong order.
      becomeThread(0);
      const pageFrom1 = connectPeer(1);
      const pageFrom2 = connectPeer(2);

      await pageFrom1.send(startEnvelopes);
      assert.isTrue(isAlive(process.pid));

      await pageFrom2.send(toldEnvelopes);
      sinon.assert.notCalled(Threads.handlers.told);

      let wasAlive = null;

      Threads.handlers.told = () => {
        wasAlive = isAlive(process.pid);
      };

      await pageFrom1.send(pageEnvelopes);

      assert.isFalse(wasAlive);
    });
  });

  describe("after an own kill", () => {
    const kill = (pid) => Erlang["exit/2"](pid, killAtom);

    it("the process counts as ended at once, and when its end is reported", async () => {
      const peer = connectPeer(1);
      const pid = spawnOn(1);
      const other = spawnOn(1);

      kill(pid);

      assert.isFalse(isAlive(pid));
      assert.isTrue(isAlive(other));

      const numbers = [3, 4].map((index) => ProcessNumber.encode(0, 1, index));

      // The start, which was reported before the kill arrived.
      await peer.send([
        envelope(
          statusEntry(1, 1, {
            started: numbers,
            spawnCounts: [[pair(0, 1), 2]],
          }),
        ),
      ]);

      assert.isFalse(isAlive(pid));
      assert.isTrue(isAlive(other));

      await peer.send([envelope(statusEntry(1, 2, {ended: [numbers[0]]}))]);

      assert.isFalse(isAlive(pid));
      assert.isTrue(isAlive(other));
    });

    it("the process of an adopted slot counts as ended at once too", () => {
      adoptSlot(1);
      const process = startOn(1);
      clock.tick(INTERVAL);

      assert.isTrue(isAlive(process.pid));

      kill(process.pid);

      // It hasn't got the kill yet.
      assert.strictEqual(Scheduler.lookup(process.pid), process);
      assert.isFalse(isAlive(process.pid));
    });

    it("an exit signal with another reason changes nothing", () => {
      connectPeer(1);
      const pid = spawnOn(1);

      Erlang["exit/2"](pid, Type.atom("normal"));

      assert.isTrue(isAlive(pid));
    });

    it("a root process or a device still counts as alive", () => {
      becomeThread(1);
      connectPeer(0);
      connectPeer(2);

      for (const pid of [
        pidOf(0, 0, 0),
        pidOf(0, 0, 1),
        pidOf(0, 0, 2),
        pidOf(2, 2, 0),
      ]) {
        kill(pid);
        assert.isTrue(isAlive(pid));
      }
    });
  });

  describe("for an adopted slot", () => {
    it("the page and the slot answer from the reports, not from the shared table", () => {
      adoptSlot(1);
      const process = startOn(1);
      clock.tick(INTERVAL);

      end(process);

      assert.isNull(Scheduler.lookup(process.pid));
      assert.isTrue(isAlive(process.pid));

      clock.tick(INTERVAL);

      assert.isFalse(isAlive(process.pid));
    });

    it("code of the slot finds the page's processes", () => {
      adoptSlot(1);
      const process = startOn(0);

      assert.isTrue(actingFor(1, () => isAlive(process.pid)));

      end(process);
      clock.tick(INTERVAL);

      assert.isFalse(actingFor(1, () => isAlive(process.pid)));
      assert.isTrue(actingFor(1, () => isAlive(ERTS.INIT_PID)));
    });

    it("a made-up PID and the slot's root process aren't alive", () => {
      adoptSlot(1);
      startOn(1);

      assert.isFalse(isAlive(pidOf(1, 1, 4)));
      assert.isFalse(isAlive(pidOf(1, 1, 0)));
    });

    it("a made-up PID with a number past the safe integers isn't alive", () => {
      adoptSlot(1);

      const pid = Erlang["list_to_pid/1"](
        Type.charlist("<0.268435455.4294967295>"),
      );

      assert.isFalse(actingFor(1, () => isAlive(pid)));
    });

    it("the other threads get the reports of its processes", async () => {
      const peer = connectPeer(2);
      adoptSlot(1);

      const process = startOn(1);
      clock.tick(INTERVAL);

      assert.deepStrictEqual(statusEntries(await peer.sent()), [
        {
          started: [process.id],
          ended: [],
          spawnCounts: [[pair(1, 1), 1]],
        },
      ]);
    });
  });

  describe("snapshot() and restore()", () => {
    it("give a new worker what the page knows, its own changes included", async () => {
      const peer = connectPeer(1);
      const number = ProcessNumber.encode(1, 1, 4);

      await peer.send([
        envelope(
          statusEntry(1, 1, {
            started: [number],
            spawnCounts: [[pair(1, 1), 2]],
          }),
        ),
      ]);

      const process = startOn(0);
      const ended = startOn(0);
      end(ended);

      const snapshot = structuredClone(Threads.snapshot());

      // The page has told the others.
      assert.lengthOf(statusEntries(await peer.sent()), 1);
      assert.strictEqual(clock.countTimers(), 0);

      becomeThread(2, snapshot);
      connectPeer(0);

      assert.isTrue(isAlive(process.pid));
      assert.isFalse(isAlive(ended.pid));
      assert.isFalse(isAlive(pidOf(1, 1, 3)));
      assert.isTrue(isAlive(pidOf(1, 1, 4)));
      assert.isFalse(isAlive(pidOf(1, 1, 5)));
      assert.isFalse(isAlive(pidOf(0, 0, 5)));
    });
  });
});
