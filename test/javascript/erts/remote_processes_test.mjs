/* eslint-disable hologram/no-term-field-access -- the envelopes and processes, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  sinon,
  waitForEventLoop,
} from "../support/helpers.mjs";

import Deserializer from "../../../assets/js/deserializer.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import EtsTables from "../../../assets/js/erts/ets_tables.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessNumber from "../../../assets/js/erts/process_number.mjs";
import RemoteProcesses from "../../../assets/js/erts/remote_processes.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("RemoteProcesses", () => {
  const originalHandlers = Threads.handlers;
  const originalScheduler = ERTS.scheduler;
  const originalWorkerPool = ERTS.workerPool;

  const erlang = Type.atom("erlang");

  let ports;

  // The worker's ends of the channels of connectWorker(), by its slot.
  let peerPorts;

  // The lambda registry can't be emptied, so each test uses a module of its own.
  let moduleCounter = 0;

  const a = Type.atom("a");
  const b = Type.atom("b");
  const c = Type.atom("c");

  // Goes on with the faked timers of the timer tests too.
  const waitUntil = async (condition) => {
    while (!condition()) {
      await new Promise((resolve) => setImmediate(resolve));
    }
  };

  const openChannel = () => {
    const {port1, port2} = new MessageChannel();
    ports.push(port1, port2);

    return [port1, port2];
  };

  // Makes this thread the worker with the slot, with a root process that has that worker's PID.
  const becomeWorker = (slot) => {
    Scheduler.reset();
    Threads.ownSlot = slot;
  };

  // Connects a slot of this thread with a started worker, and returns the envelopes the worker gets.
  const connectWorker = (peerSlot, slot = 0) => {
    const [port1, port2] = openChannel();
    const received = [];
    port2.onmessage = ({data}) => received.push(data);
    peerPorts.set(peerSlot, port2);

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

  // Sends the body to this thread as the worker with the slot.
  const postFrom = (peerSlot, body, knownSpawns = []) =>
    peerPorts.get(peerSlot).postMessage({
      body: body,
      clock: 0,
      knows: {entries: [], spawns: knownSpawns},
      now: 0,
    });

  // Returns once everything posted to this thread before has been handled.
  const settle = async (slot, peerSlot) => {
    const type = "settle";
    let isSettled = false;

    Threads.handlers[type] = () => {
      isSettled = true;
    };

    Threads.post(peerSlot, {type: type}, slot);
    await waitUntil(() => isSettled);
  };

  // The PID of a process that the slot has started itself. This thread knows nothing of it.
  const remotePid = (slot, index = 3) =>
    Scheduler.pidFor(ProcessNumber.encode(slot, slot, index));

  // The PID of the root process of the worker with the slot.
  const rootPidOf = (slot) => Scheduler.pidFor(ProcessNumber.ofRoot(slot));

  // Calls fun with the slot as the acting one, and returns its result.
  const actingFor = (slot, fun) => {
    const stub = sinon.stub(Threads, "actingSlot").get(() => slot);

    try {
      return fun();
    } finally {
      stub.restore();
    }
  };

  // A reference that the slot has made.
  const referenceOf = (slot) => actingFor(slot, () => ERTS.uniqueReference());

  // Starts a process of this thread that lives on the slot and waits after its first turn, in which it
  // calls fun.
  const startOn = (slot, fun = () => {}) => {
    const process = actingFor(slot, () =>
      Scheduler.spawn(() => {
        fun();
        return Scheduler.pause((stack) => stack.pop());
      }, []),
    );

    Scheduler.run();

    return process;
  };

  const kill = (process) =>
    Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("kill"), "exit");

  const bodyTypes = (envelopes) => envelopes.map(({body}) => body.type);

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

  const createTable = (heirSetting) =>
    EtsTables.create({
      hasDecentralizedCounters: false,
      hasReadConcurrency: false,
      heir: heirSetting,
      isCompressed: false,
      isNamed: false,
      keypos: 1,
      name: Type.atom("my_table"),
      protection: "protected",
      type: "set",
      writeConcurrency: false,
    });

  // No thread can send another one a plain JS function.
  const unwritableFun = () => compiledFun([() => null]);

  beforeEach(() => {
    ports = [];
    peerPorts = new Map();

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
      becomeWorker(1);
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

  describe("send()", () => {
    it("posts the message to the home of the process", async () => {
      const received = connectWorker(1);

      Scheduler.send(remotePid(1), a);
      Scheduler.send(remotePid(1), b, true);

      const envelopes = await receive(received, 2);
      const number = ProcessNumber.encode(1, 1, 3);

      assert.deepStrictEqual(
        envelopes.map(({body}) => ({
          ...body,
          message: Deserializer.deserialize(body.message),
        })),
        [
          {type: "message", number: number, message: a, isPriority: false},
          {type: "message", number: number, message: b, isPriority: true},
        ],
      );
    });

    it("delivers the message at the home", async () => {
      adoptSlot(1);
      const process = startOn(1);
      const message = Type.tuple([a, Type.list([b]), process.pid]);

      Scheduler.send(process.pid, message);

      // It goes over the channel, also between two slots of one thread.
      assert.deepStrictEqual(process.mailbox.toArray(), []);

      await waitUntil(() => process.mailbox.toArray().length > 0);
      assert.deepStrictEqual(process.mailbox.toArray(), [message]);
    });

    it("puts a message with priority first", async () => {
      adoptSlot(1);
      const process = startOn(1);

      Scheduler.send(process.pid, a);
      Scheduler.send(process.pid, b, true);
      await settle(0, 1);

      assert.deepStrictEqual(process.mailbox.toArray(), [b, a]);
    });

    it("keeps the order of messages sent by PID and by alias", async () => {
      adoptSlot(1);
      const process = startOn(1);
      const ref = referenceOf(1);
      Scheduler.alias(process, ref, "explicit_unalias", false);

      Scheduler.send(process.pid, a);
      Scheduler.sendToAlias(ref, b);
      Scheduler.send(process.pid, c);
      await settle(0, 1);

      assert.deepStrictEqual(process.mailbox.toArray(), [a, b, c]);
    });

    it("goes over the channel from an adopted slot to the page's own one", async () => {
      adoptSlot(1);
      const receiver = startOn(0);

      startOn(1, () => Scheduler.send(receiver.pid, a));
      assert.deepStrictEqual(receiver.mailbox.toArray(), []);

      await settle(1, 0);
      assert.deepStrictEqual(receiver.mailbox.toArray(), [a]);
    });

    it("goes straight to a process of the sender's slot", () => {
      adoptSlot(1);
      const receiver = startOn(1);

      startOn(1, () => Scheduler.send(receiver.pid, a));

      assert.deepStrictEqual(receiver.mailbox.toArray(), [a]);
    });

    describe("by the page's root process while it handles envelopes", () => {
      let process;

      // Has the page's root process run fun as the handler of an envelope for the slot, at once.
      const handleOn = (slot, fun) => {
        const [port] = openChannel();
        Threads.connect(slot, 2, port);
        Threads.handlers.run = ({fun}) => fun();

        port.onmessage({
          data: {
            body: {type: "run", fun: fun},
            clock: 0,
            knows: {entries: [], spawns: []},
            now: 0,
          },
        });
      };

      beforeEach(() => {
        adoptSlot(1);
        process = startOn(1);
      });

      it("keeps the order, whichever slot each envelope was for", async () => {
        handleOn(0, () => Scheduler.send(process.pid, a));
        handleOn(1, () => Scheduler.send(process.pid, b));
        await settle(0, 1);

        assert.deepStrictEqual(process.mailbox.toArray(), [a, b]);
      });

      it("keeps the order of messages sent by PID and by alias", async () => {
        const ref = referenceOf(1);
        Scheduler.alias(process, ref, "explicit_unalias", false);

        handleOn(0, () => Scheduler.send(process.pid, a));
        handleOn(1, () => Scheduler.sendToAlias(ref, b));
        await settle(0, 1);

        assert.deepStrictEqual(process.mailbox.toArray(), [a, b]);
      });
    });

    it("drops the message for a process that has ended", async () => {
      adoptSlot(1);
      const process = startOn(1);
      kill(process);

      Scheduler.send(process.pid, a);
      await settle(0, 1);

      assert.isNull(Scheduler.lookup(process.pid));
    });

    it("sends and starts nothing for a made-up PID of an unstarted slot", () => {
      ERTS.workerPool = {startSlot: sinon.spy()};

      Scheduler.send(remotePid(9), a);

      sinon.assert.notCalled(ERTS.workerPool.startSlot);
    });

    it("sends nothing for a made-up PID from a worker", async () => {
      becomeWorker(1);
      const receivedByPage = connectWorker(0, 1);
      const received = connectWorker(9, 1);
      Threads.slotStates.clear();

      Scheduler.send(remotePid(9), a);
      await waitForEventLoop();

      assert.lengthOf(receivedByPage, 0);
      assert.lengthOf(received, 0);
    });

    it("starts the unstarted slot of a process that another thread has told of", async () => {
      let received;

      connectWorker(1);

      ERTS.workerPool = {
        startSlot: sinon.spy((slot) => {
          received = connectWorker(slot);
        }),
      };

      let isTold = false;

      Threads.handlers.told = () => {
        isTold = true;
      };

      postFrom(1, {type: "told"}, [[ProcessNumber.slotPair(1, 2), 1]]);
      await waitUntil(() => isTold);

      Scheduler.send(Scheduler.pidFor(ProcessNumber.encode(1, 2, 3)), a);

      sinon.assert.calledOnceWithExactly(ERTS.workerPool.startSlot, 2);
      assert.deepStrictEqual(bodyTypes(await receive(received, 1)), [
        "message",
      ]);
    });

    it("raises when the message can't be written, with nothing sent", async () => {
      const received = connectWorker(1);

      assert.throws(() => Scheduler.send(remotePid(1), unwritableFun()));
      assert.throws(() =>
        Scheduler.sendToAlias(referenceOf(1), unwritableFun()),
      );

      await waitForEventLoop();
      assert.lengthOf(received, 0);
    });

    it("delivers a message that can't be written to a process of the sender's slot", () => {
      const process = startOn(0);
      const fun = unwritableFun();

      Scheduler.send(process.pid, fun);

      assert.strictEqual(process.mailbox.toArray()[0], fun);
    });

    it("reports a message that can't be read, and goes on with the next ones", async () => {
      const originalReportError = globalThis.reportError;
      globalThis.reportError = sinon.stub();

      try {
        adoptSlot(1);
        const process = startOn(1);

        // The serializer's delimiter is in the name of the node.
        Scheduler.send(process.pid, Type.pid("a\x7Fb@host", [1, 2, 3]));
        Scheduler.send(process.pid, a);
        await settle(0, 1);

        sinon.assert.calledOnce(globalThis.reportError);
        assert.deepStrictEqual(process.mailbox.toArray(), [a]);
      } finally {
        globalThis.reportError = originalReportError;
      }
    });
  });

  describe("sendToAlias()", () => {
    it("posts the message to the slot that made the alias", async () => {
      const received = connectWorker(1);
      const ref = referenceOf(1);

      Scheduler.sendToAlias(ref, a, true);

      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(
        {
          ...body,
          message: Deserializer.deserialize(body.message),
          ref: Deserializer.deserialize(body.ref),
        },
        {type: "aliasMessage", ref: ref, message: a, isPriority: true},
      );
    });

    it("takes a reply alias away at the home", async () => {
      adoptSlot(1);
      const process = startOn(1);
      const ref = referenceOf(1);
      Scheduler.alias(process, ref, "reply", false);

      Scheduler.sendToAlias(ref, a);
      Scheduler.sendToAlias(ref, b);
      await settle(0, 1);

      assert.deepStrictEqual(process.mailbox.toArray(), [a]);
      assert.isNull(Scheduler.lookupAlias(ref));
    });

    it("sends nothing for a made-up reference", () => {
      ERTS.workerPool = {startSlot: sinon.spy()};

      Scheduler.sendToAlias(referenceOf(9), a);

      sinon.assert.notCalled(ERTS.workerPool.startSlot);
    });
  });

  describe("to a name on another slot of this thread", () => {
    const name = Type.atom("my_name");

    beforeEach(() => adoptSlot(1));

    it("goes over the channel, in order with what is sent by PID", async () => {
      const process = startOn(1);
      Scheduler.register(name, process);

      Scheduler.send(process.pid, a);
      assert.isTrue(Scheduler.sendToName(name, b));
      assert.deepStrictEqual(process.mailbox.toArray(), []);

      await settle(0, 1);
      assert.deepStrictEqual(process.mailbox.toArray(), [a, b]);
    });

    it("goes over the channel to the page's root process", async () => {
      const root = Scheduler.current();
      Scheduler.register(name, root);

      startOn(1, () => Scheduler.sendToName(name, a));
      assert.deepStrictEqual(root.mailbox.toArray(), []);

      await settle(1, 0);
      assert.deepStrictEqual(root.mailbox.toArray(), [a]);
    });
  });

  describe("the transfer of an ETS table to a process on another slot", () => {
    let heir;

    const transfer = (table, owner, data) =>
      Type.tuple([Type.atom("ETS-TRANSFER"), table.id, owner.pid, data]);

    beforeEach(() => {
      adoptSlot(1);
      heir = startOn(0);
    });

    it("comes after what its ended owner sent", async () => {
      let table;

      const owner = startOn(1, () => {
        table = createTable({pid: heir.pid, data: b});
        Scheduler.send(heir.pid, a);
      });

      kill(owner);
      await settle(1, 0);

      assert.strictEqual(table.owner, heir.pid);

      assert.deepStrictEqual(heir.mailbox.toArray(), [
        a,
        transfer(table, owner, b),
      ]);
    });

    it("goes to the page's root process over the channel too", async () => {
      const root = Scheduler.current();
      let table;

      const owner = startOn(1, () => {
        table = createTable({pid: root.pid, data: b});
        Scheduler.send(root.pid, a);
      });

      kill(owner);
      await settle(1, 0);

      assert.deepStrictEqual(root.mailbox.toArray(), [
        a,
        transfer(table, owner, b),
      ]);
    });

    it("has the inspected text of data that can't be written, when the owner ended", async () => {
      const data = unwritableFun();
      let table;

      const owner = startOn(1, () => {
        table = createTable({pid: heir.pid, data: data});
      });

      kill(owner);
      await settle(1, 0);

      assert.strictEqual(table.owner, heir.pid);

      assert.deepStrictEqual(heir.mailbox.toArray(), [
        transfer(table, owner, Type.bitstring(Interpreter.inspect(data))),
      ]);
    });

    it("leaves no table with an heir that ends while the data is inspected", () => {
      let table;

      const owner = startOn(1, () => {
        table = createTable({pid: heir.pid, data: unwritableFun()});
      });

      sinon.stub(Interpreter, "inspect").callsFake(() => {
        kill(heir);
        return "my text";
      });

      kill(owner);

      assert.strictEqual(EtsTables.find(table.id, "read"), "id");
      assert.isFalse(EtsTables.owned.has(heir.pid));
    });

    describe("when the code that inspects the data sends an exit signal", () => {
      const killed = Type.atom("killed");

      let other, owner, third;

      const exitMessage = (process) =>
        Type.tuple([Type.atom("EXIT"), process.pid, killed]);

      // Only for the data. The reason in the text of a ProcessExit is inspected too.
      const inspectWith = (fun) => {
        const inspect = sinon.stub(Interpreter, "inspect").returns("my text");

        inspect.onFirstCall().callsFake(() => {
          fun();
          return "my text";
        });
      };

      beforeEach(() => {
        other = startOn(0);
        third = startOn(0);
        third.trapExit = true;

        owner = startOn(1, () => {
          createTable({pid: heir.pid, data: unwritableFun()});
        });
      });

      it("ends a linked heir, and the others hear", () => {
        Scheduler.link(owner, heir);
        Scheduler.link(owner, third);
        Scheduler.link(heir, third);
        inspectWith(() => kill(heir));

        kill(owner);

        assert.deepStrictEqual(heir.exitReason, killed);
        assert.isFalse(EtsTables.owned.has(heir.pid));

        assert.deepStrictEqual(third.mailbox.toArray(), [
          exitMessage(owner),
          exitMessage(heir),
        ]);
      });

      it("ends a linked process that isn't the heir, and the others hear", async () => {
        Scheduler.link(owner, other);
        Scheduler.link(owner, third);
        Scheduler.link(other, third);
        inspectWith(() => kill(other));

        kill(owner);
        await settle(1, 0);

        assert.deepStrictEqual(other.exitReason, killed);
        assert.strictEqual(heir.mailbox.toArray().length, 1);

        assert.deepStrictEqual(third.mailbox.toArray(), [
          exitMessage(owner),
          exitMessage(other),
        ]);
      });

      it("ends the running process when it's linked to the one that ends, and the others hear", async () => {
        let hasInspected = false;
        let hasGoneOn = false;

        Scheduler.link(owner, third);
        Scheduler.link(other, third);

        inspectWith(() => {
          kill(other);
          hasInspected = true;
        });

        const runningProcess = startOn(0, () => {
          Scheduler.link(Scheduler.current(), other);
          Scheduler.link(Scheduler.current(), third);
          kill(owner);
          hasGoneOn = true;
        });

        await settle(1, 0);

        assert.isTrue(hasInspected);
        assert.isFalse(hasGoneOn);
        assert.deepStrictEqual(runningProcess.exitReason, killed);
        assert.strictEqual(heir.mailbox.toArray().length, 1);

        assert.deepStrictEqual(third.mailbox.toArray(), [
          exitMessage(owner),
          exitMessage(other),
          exitMessage(runningProcess),
        ]);
      });

      it("stops the root process's code when that is the running one", () => {
        const root = Scheduler.current();
        let hasInspected = false;

        Scheduler.link(owner, third);

        inspectWith(() => {
          kill(root);
          hasInspected = true;
        });

        let error;

        try {
          kill(owner);
        } catch (caught) {
          error = caught;
        }

        assert.isTrue(hasInspected);
        assert.strictEqual(error?.name, "ProcessExit");
        assert.deepStrictEqual(error.reason, killed);
        assert.deepStrictEqual(third.mailbox.toArray(), [exitMessage(owner)]);
      });

      it("ignores one for the root process when the loop is between two processes", () => {
        const consoleError = sinon.stub(console, "error");
        const root = Scheduler.current();

        Scheduler.link(owner, third);
        Scheduler.link(other, third);

        inspectWith(() => {
          kill(root);
          kill(other);
        });

        // The owner ends in the loop, with nothing running.
        Scheduler.resume(owner);
        Scheduler.run();

        sinon.assert.calledOnce(consoleError);
        assert.deepStrictEqual(owner.exitReason, Type.atom("normal"));
        assert.deepStrictEqual(other.exitReason, killed);

        assert.deepStrictEqual(third.mailbox.toArray(), [
          Type.tuple([Type.atom("EXIT"), owner.pid, Type.atom("normal")]),
          exitMessage(other),
        ]);
      });

      it("ends the running process with the reason of the first one that ends it", () => {
        inspectWith(() => {
          Erlang["exit/2"](Scheduler.current().pid, a);
          kill(other);
        });

        const runningProcess = startOn(0, () => {
          Scheduler.link(Scheduler.current(), other);
          kill(owner);
        });

        assert.deepStrictEqual(other.exitReason, killed);
        assert.deepStrictEqual(runningProcess.exitReason, a);
      });

      it("finds the other tables of the owner with their heirs", () => {
        let first, second, secondTableOwner;

        const ownerOfTwo = startOn(1, () => {
          first = createTable({pid: heir.pid, data: unwritableFun()});
          second = createTable({pid: other.pid, data: b});
        });

        inspectWith(() => {
          secondTableOwner = second.owner;
        });

        kill(ownerOfTwo);

        assert.strictEqual(first.owner, heir.pid);
        assert.strictEqual(secondTableOwner, other.pid);
      });

      it("delivers a later signal after a delivery that threw", () => {
        const error = new Error("my message");
        sinon.stub(Scheduler, "sendAnywayFor").throws(error);

        assert.throws(() => kill(owner), "my message");
        kill(other);

        assert.deepStrictEqual(other.exitReason, killed);
      });

      it("delivers a later signal after a reset during the delivery", () => {
        let process;

        Scheduler.link(owner, third);

        inspectWith(() => {
          Scheduler.reset();
          process = startOn(0);
          kill(process);
        });

        kill(owner);
        assert.deepStrictEqual(process.exitReason, killed);

        process = startOn(0);
        kill(process);
        assert.deepStrictEqual(process.exitReason, killed);
      });
    });

    describe("when the code that inspects the data takes back what the end sends", () => {
      let owner;

      const inspectWith = (fun) =>
        sinon.stub(Interpreter, "inspect").callsFake(() => {
          fun();
          return "my text";
        });

      const monitor = (process) => {
        const ref = ERTS.uniqueReference();

        Scheduler.monitor(
          Scheduler.current(),
          process,
          ref,
          Type.atom("process"),
          process.pid,
        );

        return ref;
      };

      const demonitor = (ref) =>
        Erlang["demonitor/2"](
          ref,
          Type.list([Type.atom("flush"), Type.atom("info")]),
        );

      beforeEach(() => {
        owner = startOn(1, () => {
          createTable({pid: heir.pid, data: unwritableFun()});
        });
      });

      it("unlink/1 drops the exit signal of the link", () => {
        inspectWith(() => Erlang["unlink/1"](owner.pid));

        const runningProcess = startOn(0, () => {
          Scheduler.link(Scheduler.current(), owner);
          kill(owner);
        });

        assert.deepStrictEqual(owner.exitReason, Type.atom("killed"));
        assert.isNull(runningProcess.exitReason);
      });

      it("unlink/1 drops the exit signal of a link made since the end too", () => {
        inspectWith(() => {
          Erlang["link/1"](owner.pid);
          Erlang["unlink/1"](owner.pid);
        });

        const runningProcess = startOn(0, () => {
          Scheduler.current().trapExit = true;
          Scheduler.link(Scheduler.current(), owner);
          kill(owner);
        });

        assert.deepStrictEqual(runningProcess.mailbox.toArray(), []);
      });

      it("demonitor/2 drops the DOWN message, and counts the monitor as active", () => {
        let ref, wasActive;

        inspectWith(() => {
          wasActive = demonitor(ref);
        });

        const runningProcess = startOn(0, () => {
          ref = monitor(owner);
          kill(owner);
        });

        assert.deepStrictEqual(wasActive, Type.boolean(true));
        assert.deepStrictEqual(runningProcess.mailbox.toArray(), []);
      });

      it("demonitor/2 flushes a DOWN message that is delivered already", () => {
        const first = startOn(0);
        Scheduler.link(first, owner);
        let ref, wasActive;

        inspectWith(() => {
          wasActive = demonitor(ref);
        });

        const runningProcess = startOn(0, () => {
          ref = monitor(first);
          kill(first);
        });

        assert.deepStrictEqual(wasActive, Type.boolean(false));
        assert.deepStrictEqual(runningProcess.mailbox.toArray(), []);
      });

      it("demonitor/2 leaves the DOWN message of another process's monitor", () => {
        const watching = startOn(0);
        const ref = ERTS.uniqueReference();
        let wasActive;

        Scheduler.monitor(
          watching,
          owner,
          ref,
          Type.atom("process"),
          owner.pid,
        );

        inspectWith(() => {
          wasActive = demonitor(ref);
        });

        kill(owner);

        assert.deepStrictEqual(wasActive, Type.boolean(false));
        assert.strictEqual(watching.mailbox.toArray().length, 1);
      });
    });

    it("leaves the data as it is for an heir on the owner's slot", () => {
      const data = unwritableFun();
      let table;

      const owner = startOn(0, () => {
        table = createTable({pid: heir.pid, data: data});
      });

      kill(owner);

      assert.strictEqual(Type.tupleGet(heir.mailbox.toArray()[0], 3), data);
      assert.strictEqual(table.owner, heir.pid);
    });

    it("raises for a gift with data that can't be written, and the owner keeps the table", () => {
      let error, table;

      const owner = startOn(1, () => {
        table = createTable(null);

        try {
          EtsTables.giveAway(table, heir, unwritableFun());
        } catch (caught) {
          error = caught;
        }
      });

      assert.isDefined(error);
      assert.strictEqual(table.owner, owner.pid);
      assert.isTrue(EtsTables.owned.get(owner.pid).has(table));
    });
  });

  describe("sendAnyway()", () => {
    const number = ProcessNumber.encode(1, 1, 3);
    const fixedText = Type.bitstring("a term that can't be inspected");

    let originalReportError, received;

    beforeEach(() => {
      originalReportError = globalThis.reportError;
      globalThis.reportError = sinon.stub();

      received = connectWorker(1);
    });

    afterEach(() => {
      globalThis.reportError = originalReportError;
    });

    // Returns the message that the worker gets.
    const sentFor = async (term) => {
      const wrap = (sentTerm) => Type.tuple([a, sentTerm]);
      RemoteProcesses.sendAnyway(number, term, wrap, 0);

      const [{body}] = await receive(received, 1);
      assert.strictEqual(body.type, "message");
      assert.strictEqual(body.number, number);

      return Deserializer.deserialize(body.message);
    };

    it("sends a term that can be written, written once", async () => {
      const serialize = sinon.spy(Serializer, "serialize");

      assert.deepStrictEqual(await sentFor(b), Type.tuple([a, b]));
      sinon.assert.calledOnce(serialize);
    });

    it("sends the inspected text of a term that can't be written", async () => {
      const term = unwritableFun();

      assert.deepStrictEqual(
        await sentFor(term),
        Type.tuple([a, Type.bitstring(Interpreter.inspect(term))]),
      );

      sinon.assert.notCalled(globalThis.reportError);
    });

    it("sends a fixed text and reports the error when the term can't be inspected either", async () => {
      const error = new Error("my message");
      sinon.stub(Interpreter, "inspect").throws(error);

      assert.deepStrictEqual(
        await sentFor(unwritableFun()),
        Type.tuple([a, fixedText]),
      );

      sinon.assert.calledOnceWithExactly(globalThis.reportError, error);
    });

    it("doesn't raise when the error can't be reported", async () => {
      sinon.stub(Interpreter, "inspect").throws(new Error("my message"));
      globalThis.reportError.throws(new Error("my other message"));

      assert.deepStrictEqual(
        await sentFor(unwritableFun()),
        Type.tuple([a, fixedText]),
      );
    });
  });

  describe("a worker's root process", () => {
    const messageBody = (number, term) => ({
      type: "message",
      number: number,
      message: Serializer.serialize(term, "client"),
      isPriority: false,
    });

    describe("in the worker", () => {
      let receivedByPage, root;

      beforeEach(() => {
        becomeWorker(1);
        receivedByPage = connectWorker(0, 1);
        root = Scheduler.current();
      });

      it("has a PID of its own", () => {
        const pid = Erlang["self/0"]();

        assert.strictEqual(pid, root.pid);
        assert.deepStrictEqual(pid, rootPidOf(1));
        assert.notDeepEqual(pid, ERTS.INIT_PID);
      });

      it("is alive, for its own code and for a process", () => {
        const isAlive = () => Erlang["is_process_alive/1"](root.pid);
        let inProcess;

        startOn(1, () => {
          inProcess = isAlive();
        });

        assert.deepStrictEqual(isAlive(), Type.boolean(true));
        assert.deepStrictEqual(inProcess, Type.boolean(true));
      });

      it("gets what it and a process send to its PID", async () => {
        Scheduler.send(root.pid, a);
        startOn(1, () => Scheduler.send(root.pid, b));

        assert.deepStrictEqual(root.mailbox.toArray(), [a, b]);

        await waitForEventLoop();
        assert.lengthOf(receivedByPage, 0);
      });

      it("gets what the page sends to its PID", async () => {
        postFrom(0, messageBody(root.id, a));
        await waitUntil(() => root.mailbox.toArray().length > 0);

        assert.deepStrictEqual(root.mailbox.toArray(), [a]);
      });

      it("inherits a table when another process kills the owner", async () => {
        const table = createTable({pid: root.pid, data: b});
        const owner = startOn(1);
        EtsTables.giveAway(table, owner, null);
        startOn(1, () => kill(owner));

        assert.strictEqual(table.owner, root.pid);

        assert.deepStrictEqual(root.mailbox.toArray(), [
          Type.tuple([Type.atom("ETS-TRANSFER"), table.id, owner.pid, b]),
        ]);

        await waitForEventLoop();
        assert.lengthOf(receivedByPage, 0);
      });
    });

    it("gets the page's answer to a message that has its PID", async () => {
      const received = connectWorker(1);
      const pageRoot = Scheduler.current();

      postFrom(1, messageBody(0, rootPidOf(1)));
      await waitUntil(() => pageRoot.mailbox.toArray().length > 0);

      const [pid] = pageRoot.mailbox.toArray();
      assert.deepStrictEqual(pid, rootPidOf(1));

      Scheduler.send(pid, a);
      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(body, messageBody(ProcessNumber.ofRoot(1), a));
    });

    it("doesn't exist on an adopted slot", async () => {
      adoptSlot(1);
      const pageRoot = Scheduler.current();
      let found, rootPid;

      startOn(1, () => {
        found = Scheduler.lookup(rootPidOf(1));
        rootPid = Scheduler.rootProcess().pid;
        Scheduler.send(rootPidOf(1), a);
      });

      Scheduler.send(rootPidOf(1), b);
      await settle(0, 1);

      assert.isNull(found);
      assert.isNull(Scheduler.lookup(rootPidOf(1)));
      assert.strictEqual(rootPid, ERTS.INIT_PID);
      assert.strictEqual(pageRoot.pid, ERTS.INIT_PID);
      assert.deepStrictEqual(pageRoot.mailbox.toArray(), []);
    });
  });

  it("a device drops a reply that can't be written for the slot", async () => {
    const received = connectWorker(1);

    StandardDevices.reset();
    StandardDevices.terminal = {write: () => {}};

    try {
      const request = Type.tuple([
        Type.atom("io_request"),
        remotePid(1),
        unwritableFun(),
        Type.tuple([
          Type.atom("put_chars"),
          Type.atom("unicode"),
          Type.bitstring("my_text"),
        ]),
      ]);

      Scheduler.send(StandardDevices.userPid, request);

      await waitForEventLoop();
      assert.lengthOf(received, 0);
    } finally {
      StandardDevices.reset();
    }
  });

  describe("the page's own processes, from a worker", () => {
    let receivedByPage;

    beforeEach(() => {
      becomeWorker(1);
      receivedByPage = connectWorker(0, 1);
    });

    const numbers = async (count) =>
      (await receive(receivedByPage, count)).map(({body}) => body.number);

    it("get what a process sends to PIDs 0 to 2", async () => {
      startOn(1, () => {
        for (const number of [0, 1, 2]) {
          Scheduler.send(Scheduler.pidFor(number), a);
        }
      });

      assert.deepStrictEqual(await numbers(3), [0, 1, 2]);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("get what is sent to the devices by name", async () => {
      assert.isTrue(Scheduler.sendToName(Type.atom("user"), a));
      assert.isTrue(Scheduler.sendToName(Type.atom("standard_error"), a));

      assert.deepStrictEqual(await numbers(2), [1, 2]);
    });

    it("get what the worker's root process sends to PIDs 0 to 2", async () => {
      for (const number of [0, 1, 2]) {
        Scheduler.send(Scheduler.pidFor(number), a);
      }

      assert.deepStrictEqual(await numbers(3), [0, 1, 2]);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("don't get what is sent to the worker's root process by its name", async () => {
      const name = Type.atom("my_name");
      Scheduler.register(name, Scheduler.current());

      startOn(1, () => Scheduler.sendToName(name, a));

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a]);

      await waitForEventLoop();
      assert.lengthOf(receivedByPage, 0);
    });
  });

  it("the page's devices answer what comes from a worker", async () => {
    const printed = [];

    StandardDevices.reset();
    StandardDevices.terminal = {write: (text) => printed.push(text)};

    try {
      const received = connectWorker(1);

      const request = Type.tuple([
        Type.atom("io_request"),
        remotePid(1),
        Type.atom("my_ref"),
        Type.tuple([
          Type.atom("put_chars"),
          Type.atom("unicode"),
          Type.bitstring("my_text"),
        ]),
      ]);

      postFrom(1, {
        type: "message",
        number: 1,
        message: Serializer.serialize(request, "client"),
        isPriority: false,
      });

      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(printed, ["my_text"]);
      assert.strictEqual(body.number, ProcessNumber.encode(1, 1, 3));
      assert.deepStrictEqual(
        Deserializer.deserialize(body.message),
        Type.tuple([
          Type.atom("io_reply"),
          Type.atom("my_ref"),
          Type.atom("ok"),
        ]),
      );
    } finally {
      StandardDevices.reset();
    }
  });

  describe("message timers", () => {
    let clock, key, ref;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      ref = ERTS.uniqueReference();
      key = Type.encodeMapKey(ref);
    });

    afterEach(() => {
      Scheduler.reset();
      clock.restore();
    });

    describe("for a process of a worker", () => {
      const number = ProcessNumber.encode(1, 1, 3);
      let received;

      beforeEach(() => {
        received = connectWorker(1);
      });

      it("post the message when they expire", async () => {
        Scheduler.startTimer(ref, remotePid(1), a, 100);

        const [{body: watchBody}] = await receive(received, 1);

        assert.deepStrictEqual(watchBody, {
          type: "watchTimer",
          key: key,
          number: number,
        });

        assert.strictEqual(Scheduler.readTimer(ref), 100);

        clock.tick(101);

        const [, {body: unwatchBody}, {body}] = await receive(received, 3);

        assert.deepStrictEqual(unwatchBody, {
          type: "unwatchTimer",
          key: key,
          number: number,
        });

        assert.strictEqual(body.type, "message");
        assert.strictEqual(body.number, number);
        assert.deepStrictEqual(Deserializer.deserialize(body.message), a);
        assert.isNull(Scheduler.readTimer(ref));
      });

      it("tell the home when they're cancelled", async () => {
        Scheduler.startTimer(ref, remotePid(1), a, 100);

        assert.strictEqual(Scheduler.cancelTimer(ref), 100);
        assert.strictEqual(clock.countTimers(), 0);

        assert.deepStrictEqual(bodyTypes(await receive(received, 2)), [
          "watchTimer",
          "unwatchTimer",
        ]);
      });

      it("raise when the message can't be written, with no timer set", async () => {
        assert.throws(() =>
          Scheduler.startTimer(ref, remotePid(1), unwritableFun(), 100),
        );

        assert.isNull(Scheduler.readTimer(ref));
        assert.strictEqual(clock.countTimers(), 0);

        Scheduler.send(remotePid(1), a);
        assert.deepStrictEqual(bodyTypes(await receive(received, 1)), [
          "message",
        ]);
      });

      it("go when the home says that the process has ended", async () => {
        Scheduler.startTimer(ref, remotePid(1), a, 100);

        postFrom(1, {type: "timerEvent", keys: [key], event: "ended"});
        await waitUntil(() => Scheduler.readTimer(ref) === null);

        assert.strictEqual(clock.countTimers(), 0);

        // The home has forgotten the timer itself.
        Scheduler.send(remotePid(1), a);
        assert.deepStrictEqual(bodyTypes(await receive(received, 2)), [
          "watchTimer",
          "message",
        ]);
      });
    });

    it("sets none for a made-up PID", () => {
      ERTS.workerPool = {startSlot: sinon.spy()};

      Scheduler.startTimer(ref, remotePid(9), a, 100);

      assert.isNull(Scheduler.readTimer(ref));
      assert.strictEqual(clock.countTimers(), 0);
      sinon.assert.notCalled(ERTS.workerPool.startSlot);
    });

    it("go on when the process that set them has ended, from its slot", async () => {
      const received = connectWorker(2, 1);

      const setter = startOn(1, () =>
        Scheduler.startTimer(ref, remotePid(2), a, 100),
      );

      kill(setter);
      clock.tick(101);

      assert.deepStrictEqual(bodyTypes(await receive(received, 3)), [
        "watchTimer",
        "unwatchTimer",
        "message",
      ]);
    });

    it("for a name in a worker post the message for a device", async () => {
      becomeWorker(1);
      const receivedByPage = connectWorker(0, 1);

      Scheduler.startTimer(ref, Type.atom("user"), a, 100);
      clock.tick(101);

      const [{body}] = await receive(receivedByPage, 1);

      assert.strictEqual(body.type, "message");
      assert.strictEqual(body.number, 1);
    });

    it("for a name follow the name to a process on another slot", async () => {
      adoptSlot(1);
      const name = Type.atom("my_name");
      const first = startOn(0);
      const second = startOn(1);

      Scheduler.register(name, first);
      Scheduler.startTimer(ref, name, a, 100);
      Scheduler.unregister(name);
      Scheduler.register(name, second);

      clock.tick(101);
      await settle(0, 1);

      assert.deepStrictEqual(first.mailbox.toArray(), []);
      assert.deepStrictEqual(second.mailbox.toArray(), [a]);
    });

    it("for a name raise at expiry when the message can't be written", async () => {
      adoptSlot(1);
      const name = Type.atom("my_name");
      const process = startOn(1);

      Scheduler.register(name, process);
      Scheduler.startTimer(ref, name, unwritableFun(), 100);

      assert.throws(() => clock.tick(101));
      await settle(0, 1);

      assert.isNull(Scheduler.readTimer(ref));
      assert.deepStrictEqual(process.mailbox.toArray(), []);
    });

    it("for the page's root process, set in a worker, post to the page", async () => {
      becomeWorker(1);
      const receivedByPage = connectWorker(0, 1);

      startOn(1, () => Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100));
      clock.tick(101);

      const envelopes = await receive(receivedByPage, 3);

      assert.deepStrictEqual(
        envelopes.map(({body}) => [body.type, body.number]),
        [
          ["watchTimer", 0],
          ["unwatchTimer", 0],
          ["message", 0],
        ],
      );
    });

    it("for a worker's root process, set in that worker, stay there", async () => {
      becomeWorker(1);
      const receivedByPage = connectWorker(0, 1);
      const root = Scheduler.current();

      Scheduler.startTimer(ref, root.pid, a, 100);
      clock.tick(101);

      assert.deepStrictEqual(root.mailbox.toArray(), [a]);

      // The first thing that the page gets.
      Threads.post(0, {type: "last"}, 1);
      assert.deepStrictEqual(bodyTypes(await receive(receivedByPage, 1)), [
        "last",
      ]);
    });

    it("for a worker's root process, set in the page, post to the worker", async () => {
      const received = connectWorker(1);

      Scheduler.startTimer(ref, rootPidOf(1), a, 100);
      clock.tick(101);

      const envelopes = await receive(received, 3);
      const number = ProcessNumber.ofRoot(1);

      assert.deepStrictEqual(
        envelopes.map(({body}) => [body.type, body.number]),
        [
          ["watchTimer", number],
          ["unwatchTimer", number],
          ["message", number],
        ],
      );
    });

    describe("for a process of an adopted slot", () => {
      let process;

      beforeEach(() => {
        adoptSlot(1);
        process = startOn(1);
      });

      const suspend = () => Scheduler.suspend(Scheduler.current(), process);
      const unsuspend = () => Scheduler.unsuspend(Scheduler.current(), process);

      // The home's answers have come back then too.
      const settleBoth = async () => {
        await settle(0, 1);
        await settle(1, 0);
      };

      it("send the message", async () => {
        Scheduler.startTimer(ref, process.pid, a, 100);
        await settleBoth();
        assert.strictEqual(process.remoteTimers.size, 1);

        clock.tick(101);
        await settle(0, 1);

        assert.deepStrictEqual(process.mailbox.toArray(), [a]);
        assert.strictEqual(process.remoteTimers.size, 0);
      });

      it("are dropped when it ends", async () => {
        Scheduler.startTimer(ref, process.pid, a, 100);
        await settle(0, 1);

        kill(process);
        await settle(1, 0);

        assert.isNull(Scheduler.readTimer(ref));
        assert.strictEqual(clock.countTimers(), 0);
        assert.isNull(process.remoteTimers);
      });

      it("are dropped when it had ended before", async () => {
        kill(process);

        Scheduler.startTimer(ref, process.pid, a, 100);
        assert.strictEqual(Scheduler.readTimer(ref), 100);
        await settleBoth();

        assert.isNull(Scheduler.readTimer(ref));
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("stand still while it's suspended", async () => {
        Scheduler.startTimer(ref, process.pid, a, 100);
        await settleBoth();

        suspend();
        await settleBoth();
        clock.tick(1_000);
        assert.strictEqual(Scheduler.readTimer(ref), 100);

        unsuspend();
        await settleBoth();
        clock.tick(101);
        await settle(0, 1);

        assert.deepStrictEqual(process.mailbox.toArray(), [a]);
      });

      it("with one deadline expire in order after a suspend", async () => {
        const otherRef = ERTS.uniqueReference();
        Scheduler.startTimer(ref, process.pid, a, 100.5);
        Scheduler.startTimer(otherRef, process.pid, b, 100.5);
        await settleBoth();

        // A clock that moves between any two reads of it, and more so during the pause.
        const now = performance.now;
        let time = 0;
        let step = 10;
        performance.now = () => (time += step);

        suspend();
        await settleBoth();
        step = 1;
        unsuspend();
        await settleBoth();
        performance.now = now;

        clock.tick(200);
        await settle(0, 1);

        assert.deepStrictEqual(process.mailbox.toArray(), [a, b]);
      });

      it("stand still when it was suspended before", async () => {
        suspend();

        Scheduler.startTimer(ref, process.pid, a, 100);
        await settleBoth();

        clock.tick(1_000);
        assert.strictEqual(Scheduler.readTimer(ref), 100);
      });
    });
  });
});
