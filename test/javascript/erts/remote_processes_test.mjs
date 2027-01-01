/* eslint-disable hologram/no-term-field-access -- the envelopes and processes, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  sinon,
  waitForEventLoop,
} from "../support/helpers.mjs";

import Deserializer from "../../../assets/js/deserializer.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessNumber from "../../../assets/js/erts/process_number.mjs";
import RemoteProcesses from "../../../assets/js/erts/remote_processes.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("RemoteProcesses", () => {
  const originalHandlers = Threads.handlers;
  const originalScheduler = ERTS.scheduler;
  const originalWorkerPool = ERTS.workerPool;

  const erlang = Type.atom("erlang");

  let ports;

  // The lambda registry can't be emptied, so each test uses a module of its own.
  let moduleCounter = 0;

  const waitUntil = async (condition) => {
    while (!condition()) {
      await waitForEventLoop();
    }
  };

  const openChannel = () => {
    const {port1, port2} = new MessageChannel();
    ports.push(port1, port2);

    return [port1, port2];
  };

  // Connects a slot of this thread with a started worker, and returns the envelopes the worker gets.
  const connectWorker = (peerSlot, slot = 0) => {
    const [port1, port2] = openChannel();
    const received = [];
    port2.onmessage = ({data}) => received.push(data);

    Threads.slotStates.set(peerSlot, "ready");
    Threads.connect(slot, peerSlot, port1);

    return received;
  };

  // Makes the page stand in for the slot, so what is sent there comes back to this thread.
  const adoptSlot = (slot) => {
    const [port1, port2] = openChannel();

    Threads.slotStates.set(slot, "adopted");
    Threads.connect(0, slot, port1);
    Threads.connect(slot, 0, port2);
  };

  const receive = async (received, count) => {
    await waitUntil(() => received.length >= count);
    return received;
  };

  const applyEntry = (name, ...args) => ({
    type: "apply",
    module: erlang,
    name: Type.atom(name),
    args: Type.list(args),
  });

  const entry = applyEntry("self");

  // Spawns a process with the slot picked for it, as the spawn functions do.
  const spawnOn = (slot, describedEntry, opts) => {
    Threads.nextSpawnSlot = slot;
    return Scheduler.spawnDescribed(describedEntry, opts);
  };

  // Returns the process with the PID once it has come to its home and ended, along with what it had before
  // it ran, when its end drops that.
  const arrival = async (pid) => {
    const startDescribed = Scheduler.startDescribed;
    let atStart = null;

    sinon.stub(Scheduler, "startDescribed").callsFake((...args) => {
      const process = startDescribed(...args);

      atStart = {
        flags: process.flags,
        found: Scheduler.lookup(pid),
        groupLeader: process.groupLeader,
        origin: process.origin,
        process: process,
        stack: [...process.stack],
      };

      return process;
    });

    await waitUntil(() => atStart !== null);
    await waitUntil(() => atStart.process.exitReason !== null);

    assert.strictEqual(atStart.found, atStart.process);

    return atStart;
  };

  // A compiled fun without args that returns its env values in a tuple. Its code is there only when it's
  // defined.
  const compiledFun = (env, isDefined = true) => {
    const module = `remote_processes_test_module_${++moduleCounter}`;
    const name = "-my_fun/0-fun-0-";

    if (isDefined) {
      Interpreter.defineCompiledLambda(
        module,
        name,
        env.length,
        0,
        12345,
        (...values) => Type.tuple(values),
      );
    }

    return Type.compiledFunction(
      Type.atom(module),
      name,
      0,
      0,
      12345,
      env,
      isDefined
        ? Interpreter.compiledLambda(module, 0, 12345).lambda
        : Interpreter.PENDING_LAMBDA,
    );
  };

  // No thread can send another one a plain JS function.
  const unwritableFun = () => compiledFun([() => null]);

  beforeEach(() => {
    ports = [];

    Scheduler.reset();
    Threads.reset();

    Threads.handlers = {...originalHandlers};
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
    ERTS.pageOrigin = null;
    ERTS.scheduler = originalScheduler;
    ERTS.systemFlags.reset();
    ERTS.threads = null;
    ERTS.workerPool = originalWorkerPool;
  });

  it("handles the spawn bodies that arrive", () => {
    assert.strictEqual(originalHandlers.spawn, RemoteProcesses.handleSpawn);
  });

  describe("spawn()", () => {
    it("returns at once the PID of a process that lives on the slot", () => {
      connectWorker(1);

      const pid1 = spawnOn(1, entry);
      const pid2 = spawnOn(1, entry);

      assert.deepStrictEqual(
        pid1,
        Scheduler.pidFor(ProcessNumber.encode(0, 1, 3)),
      );

      assert.deepStrictEqual(
        pid2,
        Scheduler.pidFor(ProcessNumber.encode(0, 1, 4)),
      );

      assert.isNull(Scheduler.lookup(pid1));
    });

    it("posts the process before anything that can have its PID", async () => {
      const received = connectWorker(1);

      spawnOn(1, entry);
      Threads.post(1, {type: "message"});

      const envelopes = await receive(received, 2);

      assert.deepStrictEqual(
        envelopes.map(({body}) => body.type),
        ["spawn", "message"],
      );
    });

    it("posts what the process starts with", async () => {
      const received = connectWorker(1);
      const origin = {epoch: 1, actorKeyChanges: 2};
      const groupLeader = Scheduler.pidFor(100);

      ERTS.pageOrigin = () => origin;
      Scheduler.current().groupLeader = groupLeader;
      ERTS.systemFlags.setProcessDefault("fullsweep_after", Type.integer(5));

      spawnOn(1, entry, {
        flags: new Map([["min_heap_size", Type.integer(300)]]),
      });

      const [{body}] = await receive(received, 1);

      assert.strictEqual(body.number, ProcessNumber.encode(0, 1, 3));
      assert.strictEqual(body.entryType, "apply");

      assert.deepStrictEqual(
        Deserializer.deserialize(body.entry),
        Type.tuple([erlang, Type.atom("self"), Type.list()]),
      );

      assert.deepStrictEqual(
        body.flags.map(([name, value]) => [
          name,
          Deserializer.deserialize(value),
        ]),
        [
          ["fullsweep_after", Type.integer(5)],
          ["min_heap_size", Type.integer(300)],
        ],
      );

      assert.deepStrictEqual(
        Deserializer.deserialize(body.groupLeader),
        groupLeader,
      );

      assert.deepStrictEqual(body.origin, origin);
    });

    it("posts null for no flags and no origin", async () => {
      const received = connectWorker(1);
      spawnOn(1, entry);
      const [{body}] = await receive(received, 1);

      assert.isNull(body.flags);
      assert.isNull(body.origin);
    });

    for (const [name, value] of [
      ["the fun", null],
      ["an arg", "arg"],
    ]) {
      it(`starts the process here when ${name} can't be written`, async () => {
        const received = connectWorker(1);
        const fun = unwritableFun();

        const pid = spawnOn(
          1,
          value === null
            ? {type: "fun", fun: fun}
            : applyEntry("apply", fun, Type.list()),
        );

        const process = Scheduler.lookup(pid);

        // No number of the other slot's is used up.
        assert.strictEqual(process.id, ProcessNumber.encode(0, 0, 3));

        assert.deepStrictEqual(
          spawnOn(1, entry),
          Scheduler.pidFor(ProcessNumber.encode(0, 1, 3)),
        );

        Scheduler.run();
        assert.strictEqual(process.status, "done");

        await receive(received, 1);
        assert.lengthOf(received, 1);
      });
    }

    it("links and monitors a process that starts here because it can't be written", () => {
      connectWorker(1);

      const pid = spawnOn(
        1,
        {type: "fun", fun: unwritableFun()},
        {
          link: {isPriority: false},
          monitor: {ref: ERTS.uniqueReference(), options: {}},
        },
      );

      const process = Scheduler.lookup(pid);

      assert.strictEqual(process.links.size, 1);
      assert.strictEqual(process.monitoredBy.size, 1);
    });

    for (const name of ["link", "monitor"]) {
      it(`raises for the ${name} option, with nothing sent`, async () => {
        const received = connectWorker(1);

        const opts = {
          link: {link: {isPriority: false}},
          monitor: {monitor: {ref: ERTS.uniqueReference(), options: {}}},
        }[name];

        assert.throws(
          () => spawnOn(1, entry, opts),
          `Function :erlang.spawn_opt/4 is not yet ported for the ${name} option with a process on another thread`,
        );

        // The next spawn goes on here, with the slot taken.
        assert.strictEqual(Threads.nextSpawnSlot, null);

        await waitForEventLoop();
        assert.lengthOf(received, 0);
      });
    }

    it("posts from the slot of the process that spawns", async () => {
      const receivedFromPage = connectWorker(1, 0);
      const receivedFromStandIn = connectWorker(1, 3);
      let pid;

      const spawner = Scheduler.startDescribed(entry, {
        number: ProcessNumber.next(3, 3),
        flags: null,
        groupLeader: Scheduler.current().groupLeader,
        origin: null,
      });

      const block = spawner.stack[0];

      spawner.stack[0] = (stack) => {
        pid = spawnOn(1, entry);
        return block(stack);
      };

      Scheduler.run();

      const [{body}] = await receive(receivedFromStandIn, 1);

      assert.strictEqual(body.number, ProcessNumber.encode(3, 1, 3));
      assert.deepStrictEqual(pid, Scheduler.pidFor(body.number));
      assert.lengthOf(receivedFromPage, 0);
    });

    it("starts an unstarted slot on the page before it posts", async () => {
      let received;

      ERTS.workerPool = {
        startSlot: sinon.spy((slot) => {
          received = connectWorker(slot);
        }),
      };

      spawnOn(2, entry);

      sinon.assert.calledOnceWithExactly(ERTS.workerPool.startSlot, 2);
      const [{body}] = await receive(received, 1);
      assert.strictEqual(body.type, "spawn");
    });

    it("asks the page to start an unstarted slot from a worker", async () => {
      Threads.ownSlot = 1;
      const receivedByPage = connectWorker(0, 1);
      const received = connectWorker(2, 1);
      Threads.slotStates.clear();

      spawnOn(2, entry);

      const [{body: startBody}] = await receive(receivedByPage, 1);
      const [{body: spawnBody}] = await receive(received, 1);

      assert.deepStrictEqual(startBody, {type: "start", slot: 2});
      assert.strictEqual(spawnBody.number, ProcessNumber.encode(1, 2, 3));
    });
  });

  describe("handleSpawn()", () => {
    beforeEach(() => adoptSlot(1));

    it("starts the process with the spawner's PID on its home", async () => {
      const pid = spawnOn(1, entry);
      assert.isNull(Scheduler.lookup(pid));

      const {process} = await arrival(pid);

      assert.strictEqual(ProcessNumber.homeSlot(process.id), 1);
      assert.deepStrictEqual(process.result, pid);
    });

    it("calls a function with its args", async () => {
      const {process} = await arrival(
        spawnOn(1, applyEntry("+", Type.integer(1), Type.integer(2))),
      );

      assert.deepStrictEqual(process.result, Type.integer(3));
    });

    it("calls a fun with its captured values", async () => {
      const values = [
        Type.tuple([Type.atom("a"), Type.integer(1)]),
        Type.bitstring("abc"),
        ERTS.uniqueReference(),
      ];

      const {process} = await arrival(
        spawnOn(1, {type: "fun", fun: compiledFun(values)}),
      );

      assert.deepStrictEqual(process.result, Type.tuple(values));
    });

    it("gives the process the group leader, the flags and the origin of the spawner", async () => {
      const origin = {epoch: 1, actorKeyChanges: 2};
      const groupLeader = Scheduler.pidFor(100);

      ERTS.pageOrigin = () => origin;
      Scheduler.current().groupLeader = groupLeader;

      const pid = spawnOn(1, entry, {
        flags: new Map([["min_heap_size", Type.integer(300)]]),
      });

      // What the home has at that time doesn't matter.
      ERTS.pageOrigin = null;
      Scheduler.current().groupLeader = Scheduler.pidFor(101);
      ERTS.systemFlags.setProcessDefault("fullsweep_after", Type.integer(5));

      const atStart = await arrival(pid);

      assert.deepStrictEqual(atStart.groupLeader, groupLeader);
      assert.deepStrictEqual(atStart.origin, origin);

      assert.deepStrictEqual(
        atStart.flags,
        new Map([["min_heap_size", Type.integer(300)]]),
      );
    });

    it("gives the process no flags and no origin when it has none", async () => {
      const {flags, origin} = await arrival(spawnOn(1, entry));

      assert.isNull(flags);
      assert.isNull(origin);
    });

    it("ends the process with undef for a fun whose code isn't there", async () => {
      sinon.stub(console, "error");

      const {process} = await arrival(
        spawnOn(1, {type: "fun", fun: compiledFun([], false)}),
      );

      assert.deepStrictEqual(process.exitReason[0], Type.atom("undef"));
    });

    it("ends the process with an error when the entry can't be read", async () => {
      sinon.stub(console, "error");

      // The serializer's delimiter is in the name of the node.
      const pid = Type.pid("a\x7Fb@host", [1, 2, 3]);
      const {process} = await arrival(spawnOn(1, applyEntry("hd", pid)));

      assert.isTrue(Type.isBinary(process.exitReason[0]));
    });

    it("ends the process with an error when the group leader can't be read", async () => {
      sinon.stub(console, "error");

      const ownGroupLeader = Scheduler.current().groupLeader;
      Scheduler.current().groupLeader = Type.pid("a\x7Fb@host", [1, 2, 3]);
      const pid = spawnOn(1, entry);
      Scheduler.current().groupLeader = ownGroupLeader;

      const {groupLeader, process} = await arrival(pid);

      assert.deepStrictEqual(groupLeader, ownGroupLeader);
      assert.isTrue(Type.isBinary(process.exitReason[0]));
    });

    it("puts the start marker of the home's code on the stack", async () => {
      const originalCodeLoader = ERTS.codeLoader;
      const marker = (stack) => stack.pop();
      ERTS.codeLoader = {startMarker: () => marker};

      try {
        const {stack} = await arrival(spawnOn(1, entry));
        assert.strictEqual(stack[1], marker);
      } finally {
        ERTS.codeLoader = originalCodeLoader;
      }
    });
  });
});
