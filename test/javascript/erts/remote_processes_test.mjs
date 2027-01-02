/* eslint-disable hologram/no-term-field-access -- the envelopes and processes, not terms */

"use strict";

import {
  assert,
  assertBoxedError,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
  drainMailbox,
  sinon,
  waitForEventLoop,
} from "../support/helpers.mjs";

import Deserializer from "../../../assets/js/deserializer.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import Erlang_Ets from "../../../assets/js/erlang/ets.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramRuntimeError from "../../../assets/js/errors/runtime_error.mjs";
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
  const originalAskHandlers = RemoteProcesses.askHandlers;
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

  // Counts the tests that have ended, so nothing polls on for one that timed out.
  let endedTests = 0;

  // Goes on with the faked timers of the timer tests too.
  const waitUntil = async (condition) => {
    const endedBefore = endedTests;

    while (!condition()) {
      if (endedTests !== endedBefore) {
        throw new Error("the test has ended");
      }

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

  // Connects a slot of this thread with a started worker, and returns the envelopes the worker gets, without
  // the reports of ProcessStatus, which come between the others at any time.
  const connectWorker = (peerSlot, slot = 0) => {
    // The page always has a channel of its own to the worker too, and posts its entries there.
    if (slot !== Threads.ownSlot && !peerPorts.has(peerSlot)) {
      connectWorker(peerSlot, Threads.ownSlot);
    }

    const [port1, port2] = openChannel();
    const received = [];

    port2.onmessage = ({data}) => {
      if (data.body.kind !== "status") {
        received.push(data);
      }
    };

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

  // Returns once everything that the worker with the slot posted before has been handled.
  const settleFrom = async (peerSlot) => {
    let isSettled = false;

    Threads.handlers.settle = () => {
      isSettled = true;
    };

    postFrom(peerSlot, {type: "settle"});
    await waitUntil(() => isSettled);
  };

  // Returns the bodies of everything posted so far from the slot to the worker, whose envelopes are received.
  const bodiesSoFar = async (received, peerSlot = 1, slot = 0) => {
    const isMarker = ({body}) => body.type === "marker";

    Threads.post(peerSlot, {type: "marker"}, slot);
    await waitUntil(() => received.some(isMarker));
    received.splice(received.findIndex(isMarker), 1);

    return received.map(({body}) => body);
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

  // The scheduler catches what the code of a process throws, so a failed assertion in it would be lost.
  const rethrowFailedAssertion = ({error}) => {
    if (error?.name === "AssertionError") {
      throw error;
    }
  };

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
    rethrowFailedAssertion(process);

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

  // Lets fun run as the code of the process, which startOn() has started. Returns what fun returns.
  const runIn = (process, fun) => {
    let result;

    process.stack.push(() => Scheduler.pause((stack) => stack.pop()));

    process.next = (stack) => {
      result = fun();
      return stack.pop();
    };

    Scheduler.resume(process);
    Scheduler.run();
    rethrowFailedAssertion(process);

    return result;
  };

  const spawnFrom = (parent, slot, describedEntry, opts) =>
    runIn(parent, () => spawnOn(slot, describedEntry, opts));

  // Returns the process with the PID once it has come to its home and ended, along with what it had before
  // it ran, when its end drops that. startDescribed is what starts it.
  const arrival = async (pid, startDescribed = Scheduler.startDescribed) => {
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

  const createTable = (heirSetting, isNamed = false) =>
    EtsTables.create({
      hasDecentralizedCounters: false,
      hasReadConcurrency: false,
      heir: heirSetting,
      isCompressed: false,
      isNamed: isNamed,
      keypos: 1,
      name: Type.atom("my_table"),
      protection: "protected",
      type: "set",
      writeConcurrency: false,
    });

  // No thread can send another one a plain JS function.
  const unwritableFun = () => compiledFun([() => null]);

  // Calls fun each time it's written for another thread.
  const termRunning = (fun) =>
    compiledFun([
      {
        toJSON: () => {
          fun();
          return null;
        },
      },
    ]);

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
    ++endedTests;
    sinon.restore();

    ports.forEach((port) => port.close());

    Scheduler.reset();
    Threads.reset();

    RemoteProcesses.askHandlers = originalAskHandlers;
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

    it("uses up no number when a flag can't be written", () => {
      connectWorker(1);

      assert.throws(() =>
        spawnOn(1, entry, {flags: new Map([["my_flag", unwritableFun()]])}),
      );

      assert.deepStrictEqual(
        spawnOn(1, entry),
        Scheduler.pidFor(ProcessNumber.encode(0, 1, 3)),
      );
    });

    it("starts nothing when writing the entry ends the running process", async () => {
      const received = connectWorker(1);
      const startDescribed = sinon.spy(Scheduler, "startDescribed");
      let hasGoneOn = false;

      const process = startOn(0, () => {
        const fun = termRunning(() => kill(Scheduler.current()));
        spawnOn(1, {type: "fun", fun: fun});
        hasGoneOn = true;
      });

      assert.isFalse(hasGoneOn);
      assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
      sinon.assert.notCalled(startDescribed);
      assert.deepStrictEqual(await bodiesSoFar(received), []);
    });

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

    it("links the two before the process runs, with the priority option", async () => {
      const received = connectWorker(1);
      const parent = startOn(0);

      const pid = spawnFrom(parent, 1, entry, {link: {isPriority: true}});
      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(
        [...parent.links.values()],
        [{pid, priority: true, unlinkId: null, relinkedId: null}],
      );

      assert.isTrue(body.isLinked);
      assert.strictEqual(body.parentNumber, parent.id);
    });

    it("links nothing without the link option", async () => {
      const received = connectWorker(1);
      spawnOn(1, entry);
      const [{body}] = await receive(received, 1);

      assert.isNull(Scheduler.current().links);
      assert.isFalse(body.isLinked);
    });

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

    describe("gives process_info/2 what it needs", () => {
      // Waits after its first turn, so it's still there to ask about.
      const waitingEntry = applyEntry(
        "hibernate",
        erlang,
        Type.atom("self"),
        Type.list(),
      );

      const infoOf = async (pid, item) => {
        await waitUntil(() => Scheduler.lookup(pid) !== null);

        // As the slot of the process answers another one that asks.
        return Type.tupleGet(
          Erlang["_process_info/3"](pid, Type.atom(item), true),
          1,
        );
      };

      it("parent, for a spawner that isn't a root process", async () => {
        const parent = startOn(0);
        const pid = spawnFrom(parent, 1, waitingEntry);

        assert.deepStrictEqual(await infoOf(pid, "parent"), parent.pid);
      });

      it("parent, for the page's root process", async () => {
        const pid = spawnOn(1, waitingEntry);

        assert.deepStrictEqual(await infoOf(pid, "parent"), ERTS.INIT_PID);
      });

      it("parent, for a spawner that has ended", async () => {
        const parent = startOn(0);
        const pid = spawnFrom(parent, 1, waitingEntry);
        kill(parent);

        assert.deepStrictEqual(await infoOf(pid, "parent"), parent.pid);
      });

      it("initial_call, for a function", async () => {
        const pid = spawnOn(1, waitingEntry);

        assert.deepStrictEqual(
          await infoOf(pid, "initial_call"),
          Type.tuple([erlang, Type.atom("hibernate"), Type.integer(3)]),
        );
      });

      it("initial_call, for a fun", async () => {
        const {process} = await arrival(
          spawnOn(1, {type: "fun", fun: compiledFun([])}),
        );

        assert.deepStrictEqual(
          process.initialCall,
          ERTS.callStack.newFrame("erlang", "apply", 2),
        );
      });

      it("links and monitored_by, for the spawner", async () => {
        const parent = startOn(0);

        const pid = spawnFrom(parent, 1, waitingEntry, {
          link: {isPriority: false},
          monitor: {ref: ERTS.uniqueReference(), options: {}},
        });

        const pids = Type.list([parent.pid]);

        assert.deepStrictEqual(await infoOf(pid, "links"), pids);
        assert.deepStrictEqual(await infoOf(pid, "monitored_by"), pids);
      });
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
      const originalStartMarker = Scheduler.startMarker;
      const marker = (stack) => stack.pop();
      Scheduler.startMarker = () => marker;

      try {
        const {stack} = await arrival(spawnOn(1, entry));
        assert.strictEqual(stack[1], marker);
      } finally {
        Scheduler.startMarker = originalStartMarker;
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

    it("has the name that the table had when its owner ended", async () => {
      let id, table;

      const owner = startOn(1, () => {
        createTable({
          pid: heir.pid,
          data: termRunning(() => EtsTables.rename(table, b)),
        });

        table = createTable({pid: heir.pid, data: c}, true);
        id = table.id;
      });

      kill(owner);
      await settle(1, 0);

      assert.strictEqual(table.id, b);

      assert.deepStrictEqual(
        heir.mailbox.toArray()[1],
        transfer({id}, owner, c),
      );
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
        other = startOn(1);
        third = startOn(1);
        third.trapExit = true;

        owner = startOn(1, () => {
          createTable({pid: heir.pid, data: unwritableFun()});
        });
      });

      it("ends a linked heir, and the others hear", async () => {
        Scheduler.linkPid(owner, heir.pid);
        Scheduler.link(owner, third);
        Scheduler.linkPid(heir, third.pid);
        await settle(0, 1);
        await settle(1, 0);
        inspectWith(() => kill(heir));

        kill(owner);
        await settle(0, 1);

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

        const runningProcess = startOn(1, () => {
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

      it("ends the running process when writing the data sends the signal, and the others hear", async () => {
        let hasGoneOn = false;
        const data = termRunning(() => kill(Scheduler.current()));

        const ownerOfData = startOn(1, () => {
          createTable({pid: heir.pid, data: data});
        });

        Scheduler.link(ownerOfData, third);

        const runningProcess = startOn(1, () => {
          Scheduler.link(Scheduler.current(), third);
          kill(ownerOfData);
          hasGoneOn = true;
        });

        await settle(1, 0);

        assert.isFalse(hasGoneOn);
        assert.deepStrictEqual(runningProcess.exitReason, killed);
        assert.strictEqual(heir.mailbox.toArray().length, 1);

        assert.deepStrictEqual(third.mailbox.toArray(), [
          exitMessage(ownerOfData),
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

        const runningProcess = startOn(1, () => {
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

        const runningProcess = startOn(1, () => {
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

        const runningProcess = startOn(1, () => {
          Scheduler.current().trapExit = true;
          Scheduler.link(Scheduler.current(), owner);
          kill(owner);
        });

        assert.deepStrictEqual(runningProcess.mailbox.toArray(), []);
      });

      it("link/1 does nothing while the exit signal of the last link waits", () => {
        let result;

        inspectWith(() => {
          result = Erlang["link/1"](owner.pid);
        });

        const runningProcess = startOn(1, () => {
          Scheduler.current().trapExit = true;
          Scheduler.link(Scheduler.current(), owner);
          kill(owner);
        });

        assert.deepStrictEqual(result, Type.boolean(true));

        assert.deepStrictEqual(runningProcess.mailbox.toArray(), [
          Type.tuple([Type.atom("EXIT"), owner.pid, Type.atom("killed")]),
        ]);
      });

      it("link/1 gives noproc while only the exit signal to another process waits", () => {
        const other = startOn(1);
        other.trapExit = true;
        Scheduler.link(other, owner);
        inspectWith(() => Erlang["link/1"](owner.pid));

        const runningProcess = startOn(1, () => {
          Scheduler.current().trapExit = true;
          kill(owner);
        });

        assert.deepStrictEqual(runningProcess.mailbox.toArray(), [
          Type.tuple([Type.atom("EXIT"), owner.pid, Type.atom("noproc")]),
        ]);
      });

      it("demonitor/2 drops the DOWN message, and counts the monitor as active", () => {
        let ref, wasActive;

        inspectWith(() => {
          wasActive = demonitor(ref);
        });

        const runningProcess = startOn(1, () => {
          ref = monitor(owner);
          kill(owner);
        });

        assert.deepStrictEqual(wasActive, Type.boolean(true));
        assert.deepStrictEqual(runningProcess.mailbox.toArray(), []);
      });

      it("demonitor/2 flushes a DOWN message that is delivered already", () => {
        const first = startOn(1);
        Scheduler.link(first, owner);
        let ref, wasActive;

        inspectWith(() => {
          wasActive = demonitor(ref);
        });

        const runningProcess = startOn(1, () => {
          ref = monitor(first);
          kill(first);
        });

        assert.deepStrictEqual(wasActive, Type.boolean(false));
        assert.deepStrictEqual(runningProcess.mailbox.toArray(), []);
      });

      it("demonitor/2 leaves the DOWN message of another process's monitor", () => {
        const watching = startOn(1);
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

    describe("as a gift, when the code that writes the data", () => {
      // Gives the heir a table of a process on slot 1, and calls fun with the table while the data is written.
      const giveWhile = (fun, isNamed = false) => {
        let error, table;

        const owner = startOn(1, () => {
          table = createTable(null, isNamed);

          try {
            Erlang_Ets["give_away/3"](
              table.reference,
              heir.pid,
              termRunning(() => fun(table)),
            );
          } catch (caught) {
            error = caught;
          }
        });

        return {error, owner, table};
      };

      const assertBadarg = (error) =>
        assert.deepStrictEqual(error?.value, Type.atom("badarg"));

      it("changes nothing, gives the table and sends the message", async () => {
        const {error, owner, table} = giveWhile(() => {});
        await settle(1, 0);

        assert.isUndefined(error);
        assert.strictEqual(table.owner, heir.pid);
        assert.isFalse(EtsTables.owned.has(owner.pid));
        assert.strictEqual(heir.mailbox.toArray().length, 1);
      });

      it("ends the new owner, raises and leaves the table to its owner", () => {
        const {error, owner, table} = giveWhile(() => kill(heir));

        assertBadarg(error);
        assert.strictEqual(table.owner, owner.pid);
        assert.isTrue(EtsTables.owned.get(owner.pid).has(table));
        assert.isFalse(EtsTables.owned.has(heir.pid));
      });

      it("deletes the table, raises and sends nothing", async () => {
        const {error} = giveWhile((table) => EtsTables.delete(table));
        await settle(1, 0);

        assertBadarg(error);
        assert.isFalse(EtsTables.owned.has(heir.pid));
        assert.deepStrictEqual(heir.mailbox.toArray(), []);
      });

      it("gives the table to another process, raises and leaves it there", async () => {
        const other = startOn(1);

        const {error, table} = giveWhile((table) =>
          EtsTables.giveAway(table, other, null),
        );

        await settle(1, 0);

        assertBadarg(error);
        assert.strictEqual(table.owner, other.pid);
        assert.isFalse(EtsTables.owned.has(heir.pid));
        assert.deepStrictEqual(heir.mailbox.toArray(), []);
      });

      it("deletes the table and makes another with its name, raises and leaves that one", async () => {
        let other;

        const {error, owner} = giveWhile((table) => {
          EtsTables.delete(table);
          other = createTable(null, true);
        }, true);

        await settle(1, 0);

        assertBadarg(error);
        assert.strictEqual(other.owner, owner.pid);
        assert.deepStrictEqual(heir.mailbox.toArray(), []);
      });

      it("renames the table on each write, gives it with its earlier name", async () => {
        const names = [b, c, Type.atom("d")];
        let writes = 0;
        let earlierName;

        const {error, owner, table} = giveWhile((table) => {
          earlierName ??= table.id;
          EtsTables.rename(table, names[writes++]);
        }, true);

        await settle(1, 0);

        assert.isUndefined(error);
        assert.strictEqual(writes, 1);
        assert.strictEqual(table.id, b);
        assert.strictEqual(table.owner, heir.pid);

        const messages = heir.mailbox.toArray();
        assert.strictEqual(messages.length, 1);

        assert.deepStrictEqual(messages[0].slice(0, 3), [
          Type.atom("ETS-TRANSFER"),
          earlierName,
          owner.pid,
        ]);
      });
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

  it("a device's reply ends the process that sends the request when writing it does", async () => {
    const received = connectWorker(1);
    let hasGoneOn = false;

    StandardDevices.reset();
    StandardDevices.terminal = {write: () => {}};

    try {
      const process = startOn(0, () => {
        Scheduler.send(
          StandardDevices.userPid,
          Type.tuple([
            Type.atom("io_request"),
            remotePid(1),
            termRunning(() => kill(Scheduler.current())),
            Type.tuple([
              Type.atom("put_chars"),
              Type.atom("unicode"),
              Type.bitstring("my_text"),
            ]),
          ]),
        );

        hasGoneOn = true;
      });

      assert.isFalse(hasGoneOn);
      assert.deepStrictEqual(process.exitReason, Type.atom("killed"));
      assert.deepStrictEqual(await bodiesSoFar(received), []);
    } finally {
      StandardDevices.reset();
    }
  });

  describe("asks", () => {
    const label = 7;

    let originalReportError, reportErrorStub;

    beforeEach(() => {
      RemoteProcesses.askHandlers = {};

      originalReportError = globalThis.reportError;
      reportErrorStub = sinon.stub();
      globalThis.reportError = reportErrorStub;
    });

    afterEach(() => {
      globalThis.reportError = originalReportError;
    });

    // Starts a process that lives on the slot and asks the other one. Its result is {returned} with the
    // answer's term, or {caught} with the error that its continuation caught.
    const startAsking = (slot, askedSlot, op, ...args) => {
      const catcher = (stack, calledLabel, thrown) => {
        assert.strictEqual(calledLabel, label);

        const {x} = Scheduler.state;
        x[0] = thrown === undefined ? {returned: x[0]} : {caught: thrown};

        return stack.pop();
      };

      catcher.catches = true;

      const process = actingFor(slot, () =>
        Scheduler.spawn((stack) => {
          stack.push(catcher, label);
          return Scheduler.ask(askedSlot, op, args, stack.pop());
        }, []),
      );

      Scheduler.run();

      return process;
    };

    const ended = async (process) => {
      await waitUntil(() => process.exitReason !== null);
      return process;
    };

    const assertCaught = ({result}, kind, reason) => {
      assert.isTrue(HologramBoxedError.is(result.caught));
      assert.deepStrictEqual(result.caught.kind, Type.atom(kind));
      assert.deepStrictEqual(result.caught.value, reason);
    };

    const assertFailed = ({error, status}, message) => {
      assert.strictEqual(status, "failed");
      assert.instanceOf(error, HologramRuntimeError);
      assert.strictEqual(error.message, message);
    };

    describe("to an adopted slot", () => {
      beforeEach(() => {
        sinon.stub(console, "error");
        adoptSlot(1);
      });

      it("give the term that the handler returns", async () => {
        const handler = sinon.spy((args) => Type.tuple(args));
        RemoteProcesses.askHandlers.my_op = handler;

        const process = startAsking(0, 1, "my_op", a, Type.integer(1));
        assert.strictEqual(process.status, "waiting");

        await ended(process);

        assert.deepStrictEqual(process.result, {
          returned: Type.tuple([a, Type.integer(1)]),
        });

        sinon.assert.calledOnceWithExactly(handler, [a, Type.integer(1)], 0, 1);
      });

      it("raise the Erlang error that the handler throws, which isn't reported", async () => {
        const reason = Type.tuple([a, b]);
        let error;

        RemoteProcesses.askHandlers.my_op = () => {
          error = new HologramBoxedError(reason, Type.atom("exit"));
          throw error;
        };

        assertCaught(await ended(startAsking(0, 1, "my_op")), "exit", reason);

        sinon.assert.notCalled(reportErrorStub);
        assert.isFalse(Object.hasOwn(error, "message"));
        assert.isFalse(HologramBoxedError.deferring);
      });

      it("raise an Erlang error whose reason can't be written with its text", async () => {
        sinon.stub(Interpreter, "inspect").returns("my text");

        RemoteProcesses.askHandlers.my_op = () => {
          throw new HologramBoxedError(unwritableFun());
        };

        assertCaught(
          await ended(startAsking(0, 1, "my_op")),
          "error",
          Type.bitstring("my text"),
        );
      });

      it("fail the asker when the handler throws a JS error, which is reported", async () => {
        const error = new TypeError("my message");

        RemoteProcesses.askHandlers.my_op = () => {
          throw error;
        };

        assertFailed(await ended(startAsking(0, 1, "my_op")), "my message");
        sinon.assert.calledOnceWithExactly(reportErrorStub, error);
      });

      it("fail the asker when the handler throws a value that can't be read", async () => {
        RemoteProcesses.askHandlers.my_op = () => {
          throw Object.create(null);
        };

        assertFailed(
          await ended(startAsking(0, 1, "my_op")),
          "an error that can't be read",
        );
      });

      it("fail the asker when there's no handler for the op", async () => {
        const process = await ended(startAsking(0, 1, "my_op"));

        assert.strictEqual(process.status, "failed");
        sinon.assert.calledOnce(reportErrorStub);
      });

      it("fail the asker when the answer can't be written", async () => {
        const fun = unwritableFun();
        let message;

        try {
          Serializer.serialize(fun, "client");
        } catch (error) {
          message = error.message;
        }

        RemoteProcesses.askHandlers.my_op = () => fun;

        assertFailed(await ended(startAsking(0, 1, "my_op")), message);
        sinon.assert.notCalled(reportErrorStub);
      });

      it("raise the Erlang error that writing the answer raises", async () => {
        RemoteProcesses.askHandlers.my_op = () =>
          termRunning(() => {
            throw new HologramBoxedError(a);
          });

        assertCaught(await ended(startAsking(0, 1, "my_op")), "error", a);
      });

      it("fail the asker when an arg or the answer can't be read", async () => {
        // The serializer's delimiter is in the name of the node.
        const unreadable = Type.pid("a\x7Fb@host", [1, 2, 3]);
        RemoteProcesses.askHandlers.my_op = () => unreadable;

        const process1 = await ended(startAsking(0, 1, "my_op", unreadable));
        sinon.assert.calledOnce(reportErrorStub);

        const process2 = await ended(startAsking(0, 1, "my_op"));
        sinon.assert.calledOnce(reportErrorStub);

        assert.strictEqual(process1.status, "failed");
        assert.strictEqual(process2.status, "failed");
      });

      it("are answered after what was sent before them", async () => {
        const target = startOn(1);

        RemoteProcesses.askHandlers.my_op = () =>
          Type.boolean(target.exitReason === null);

        Erlang["exit/2"](target.pid, Type.atom("kill"));
        assert.isNull(target.exitReason);

        const process = await ended(startAsking(0, 1, "my_op"));

        assert.deepStrictEqual(process.result, {
          returned: Type.boolean(false),
        });
      });

      it("are answered when both slots ask each other", async () => {
        RemoteProcesses.askHandlers.my_op = ([term], peerSlot, slot) =>
          Type.tuple([term, Type.integer(peerSlot), Type.integer(slot)]);

        const process1 = startAsking(0, 1, "my_op", a);
        const process2 = startAsking(1, 0, "my_op", b);

        assert.strictEqual(process1.status, "waiting");
        assert.strictEqual(process2.status, "waiting");

        await ended(process1);
        await ended(process2);

        assert.deepStrictEqual(process1.result, {
          returned: Type.tuple([a, Type.integer(0), Type.integer(1)]),
        });

        assert.deepStrictEqual(process2.result, {
          returned: Type.tuple([b, Type.integer(1), Type.integer(0)]),
        });
      });
    });

    describe("to a worker", () => {
      let received;

      beforeEach(() => {
        received = connectWorker(1);
      });

      const answerFields = (id, term) => ({
        type: "answer",
        id: id,
        status: "ok",
        content: Serializer.serialize(term, "client"),
      });

      it("post the op and the args, with an id of their own", async () => {
        startAsking(0, 1, "my_op", a, b);
        startAsking(0, 1, "my_op");

        const [body1, body2] = await bodiesSoFar(received);

        assert.deepStrictEqual(body1, {
          type: "ask",
          id: body1.id,
          op: "my_op",
          args: [a, b].map((term) => Serializer.serialize(term, "client")),
        });

        assert.deepStrictEqual(body2.args, []);
        assert.notStrictEqual(body1.id, body2.id);
      });

      it("give each asker its own answer, in whatever order they come", async () => {
        const process1 = startAsking(0, 1, "my_op");
        const process2 = startAsking(0, 1, "my_op");
        const [body1, body2] = await bodiesSoFar(received);

        postFrom(1, answerFields(body2.id, b));
        await ended(process2);
        assert.strictEqual(process1.status, "waiting");

        postFrom(1, answerFields(body1.id, a));
        await ended(process1);

        assert.deepStrictEqual(process1.result, {returned: a});
        assert.deepStrictEqual(process2.result, {returned: b});
      });

      it("raise when an arg can't be written, with nothing sent", async () => {
        const boxedError = new HologramBoxedError(a);

        const process1 = startAsking(
          0,
          1,
          "my_op",
          termRunning(() => {
            throw boxedError;
          }),
        );

        assert.strictEqual(process1.result.caught, boxedError);

        sinon.stub(console, "error");
        const process2 = startAsking(0, 1, "my_op", unwritableFun());

        assert.instanceOf(process2.error, HologramRuntimeError);
        assert.lengthOf(await bodiesSoFar(received), 0);
      });

      it("aren't ended by a message that arrives meanwhile", async () => {
        const process = startAsking(0, 1, "my_op");
        const [{id}] = await bodiesSoFar(received);

        Scheduler.send(process.pid, b);
        Scheduler.run();

        assert.strictEqual(process.status, "waiting");
        assert.deepStrictEqual(process.mailbox.toArray(), [b]);

        postFrom(1, answerFields(id, a));
        await ended(process);

        assert.deepStrictEqual(process.result, {returned: a});
      });

      it("drop the answer for a process that was killed while it waited", async () => {
        const process = startAsking(0, 1, "my_op");
        const [{id}] = await bodiesSoFar(received);

        kill(process);
        postFrom(1, answerFields(id, a));
        await settleFrom(1);

        assert.strictEqual(process.status, "exited");
        sinon.assert.notCalled(reportErrorStub);
      });

      it("drop an answer with an unknown id, and a second one", async () => {
        const process = startAsking(0, 1, "my_op");
        const [{id}] = await bodiesSoFar(received);

        postFrom(1, answerFields(id + 1, b));
        await settleFrom(1);
        assert.strictEqual(process.status, "waiting");

        postFrom(1, answerFields(id, a));
        postFrom(1, answerFields(id, b));
        await ended(process);
        await settleFrom(1);

        assert.deepStrictEqual(process.result, {returned: a});
        sinon.assert.notCalled(reportErrorStub);
      });
    });
  });

  describe("erlang:is_process_alive/1", () => {
    const module = "erlang";
    const originalPort = Erlang["is_process_alive/1"];

    let isAlive;

    beforeEach(() => {
      // The page's bundle defines the port like this.
      isAlive = Interpreter.defineAskingPort(
        module,
        "is_process_alive",
        1,
        originalPort,
      );
    });

    afterEach(() => {
      Erlang["is_process_alive/1"] = originalPort;
    });

    // Starts a process that lives on the slot and asks for the process with the PID. Before that it calls
    // fun.
    const startAsking = (slot, pid, fun = () => {}) => {
      const process = actingFor(slot, () =>
        Scheduler.spawn(() => {
          fun();
          return isAlive.entry;
        }, [pid]),
      );

      Scheduler.run();

      return process;
    };

    const resultOf = async (process) => {
      await waitUntil(() => process.exitReason !== null);
      assert.strictEqual(process.status, "done");

      return process.result;
    };

    it("answers for a process of the slot's own without a pause", () => {
      const {pid} = startOn(0);
      const process = startAsking(0, pid);

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.boolean(true));
    });

    it("answers for a process of the slot's own without a pause in an adopted slot", () => {
      adoptSlot(1);

      const {pid} = startOn(1);
      const process = startAsking(1, pid);

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.boolean(true));
    });

    it("answers for an ended process of the slot's own without a pause", () => {
      const target = startOn(0);
      kill(target);

      const process = startAsking(0, target.pid);

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.boolean(false));
    });

    for (const [slot, targetSlot] of [
      [0, 1],
      [1, 0],
      [1, 2],
    ]) {
      it(`asks slot ${targetSlot} from slot ${slot}, both of this thread`, async () => {
        adoptSlot(1);
        adoptSlot(2);

        if (slot === 1 && targetSlot === 2) {
          const [port1, port2] = openChannel();
          Threads.connect(1, 2, port1);
          Threads.connect(2, 1, port2);
        }

        const target = startOn(targetSlot);
        const process = startAsking(slot, target.pid);

        assert.strictEqual(process.status, "waiting");
        assert.deepStrictEqual(await resultOf(process), Type.boolean(true));

        kill(target);

        assert.deepStrictEqual(
          await resultOf(startAsking(slot, target.pid)),
          Type.boolean(false),
        );
      });
    }

    it("comes after the exit signal that the asker has sent", async () => {
      adoptSlot(1);

      const target = startOn(1);

      const process = startAsking(0, target.pid, () =>
        Erlang["exit/2"](target.pid, Type.atom("kill")),
      );

      assert.isNull(target.exitReason);
      assert.deepStrictEqual(await resultOf(process), Type.boolean(false));
    });

    it("asks a worker and gives its answer", async () => {
      const received = connectWorker(1);
      const pid = remotePid(1);
      const process = startAsking(0, pid);

      const [{body}] = await receive(received, 1);

      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(body.type, "ask");
      assert.strictEqual(body.op, "isAlive");

      postFrom(1, {
        type: "answer",
        id: body.id,
        status: "ok",
        content: Serializer.serialize(Type.boolean(true), "client"),
      });

      assert.deepStrictEqual(await resultOf(process), Type.boolean(true));
    });

    it("counts a made-up PID of a slot that can't have a process as ended, and asks nobody", () => {
      const ask = sinon.spy(RemoteProcesses, "ask");
      const process = startAsking(0, remotePid(5));

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.boolean(false));
      sinon.assert.notCalled(ask);
    });

    it("gives false for a PID of a started slot that no process has", async () => {
      adoptSlot(1);

      assert.deepStrictEqual(
        await resultOf(startAsking(0, remotePid(1, 999))),
        Type.boolean(false),
      );
    });

    it("answers from what this thread knows in code that can't wait", () => {
      const ask = sinon.spy(Scheduler, "ask");
      adoptSlot(1);

      const local = startOn(0);
      const remote = startOn(1);

      assert.deepStrictEqual(isAlive(local.pid), Type.boolean(true));
      assert.deepStrictEqual(isAlive(remote.pid), Type.boolean(true));
      assert.deepStrictEqual(isAlive(remotePid(1, 999)), Type.boolean(false));
      assert.deepStrictEqual(isAlive(remotePid(5)), Type.boolean(false));

      // The process waits, so the kill is pending until the run.
      kill(remote);
      Scheduler.run();
      ERTS.threads.processStatus.report();

      assert.deepStrictEqual(isAlive(remote.pid), Type.boolean(false));
      sinon.assert.notCalled(ask);
    });
  });

  // Defines the port of the erlang module as the page's bundle does, until the test ends. Returns what starts a
  // process that lives on the slot and calls the port with the args. Before that it calls fun.
  const askingPort = (name, arity) => {
    const key = `${name}/${arity}`;
    const originalPort = Erlang[key];

    const port = Interpreter.defineAskingPort(
      "erlang",
      name,
      arity,
      originalPort,
    );

    Erlang[key] = originalPort;

    return (slot, args, fun = () => {}) => {
      const process = actingFor(slot, () =>
        Scheduler.spawn(() => {
          fun();
          return port.entry;
        }, args),
      );

      Scheduler.run();

      return process;
    };
  };

  const resultOf = async (process) => {
    await waitUntil(() => process.exitReason !== null);
    assert.strictEqual(process.status, "done");

    return process.result;
  };

  const failureOf = async (process) => {
    await waitUntil(() => process.exitReason !== null);
    assert.strictEqual(process.status, "failed");

    return process.error;
  };

  describe("erlang:process_info/2", () => {
    const undefinedAtom = Type.atom("undefined");
    const links = Type.atom("links");
    const status = Type.atom("status");
    const waiting = Type.tuple([status, Type.atom("waiting")]);

    let startAsking;

    beforeEach(() => {
      startAsking = askingPort("process_info", 2);
    });

    it("answers for a process of the slot's own without a pause", () => {
      adoptSlot(1);

      for (const slot of [0, 1]) {
        const target = startOn(slot);
        const process = startAsking(slot, [target.pid, status]);

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, waiting);

        kill(target);

        assert.deepStrictEqual(
          startAsking(slot, [target.pid, status]).result,
          undefinedAtom,
        );
      }
    });

    for (const [slot, targetSlot] of [
      [0, 1],
      [1, 0],
    ]) {
      it(`asks slot ${targetSlot} from slot ${slot}, both of this thread`, async () => {
        adoptSlot(1);

        const target = startOn(targetSlot, () =>
          ERTS.processDictionary.put(a, b),
        );

        const process = startAsking(slot, [target.pid, status]);

        assert.strictEqual(process.status, "waiting");
        assert.deepStrictEqual(await resultOf(process), waiting);

        const items = Type.list([
          Type.atom("dictionary"),
          Type.tuple([Type.atom("dictionary"), a]),
          links,
        ]);

        assert.deepStrictEqual(
          await resultOf(startAsking(slot, [target.pid, items])),
          Type.list([
            Type.tuple([
              Type.atom("dictionary"),
              Type.list([Type.tuple([a, b])]),
            ]),
            Type.tuple([Type.tuple([Type.atom("dictionary"), a]), b]),
            Type.tuple([links, Type.list()]),
          ]),
        );

        kill(target);

        assert.deepStrictEqual(
          await resultOf(startAsking(slot, [target.pid, status])),
          undefinedAtom,
        );
      });
    }

    it("has every ported item answered by another slot", async () => {
      adoptSlot(1);

      const {pid} = startOn(1);

      const names = [
        "async_dist",
        "backtrace",
        "binary",
        "catchlevel",
        "current_function",
        "current_location",
        "current_stacktrace",
        "dictionary",
        "error_handler",
        "fullsweep_after",
        "garbage_collection",
        "group_leader",
        "heap_size",
        "initial_call",
        "label",
        "last_calls",
        "links",
        "magic_ref",
        "max_heap_size",
        "message_queue_data",
        "message_queue_len",
        "messages",
        "min_bin_vheap_size",
        "min_heap_size",
        "monitored_by",
        "monitors",
        "parent",
        "priority",
        "priority_messages",
        "reductions",
        "registered_name",
        "sequential_trace_token",
        "stack_size",
        "status",
        "suspending",
        "trace",
        "trap_exit",
      ];

      const infos = await resultOf(
        startAsking(0, [pid, Type.list(names.map((name) => Type.atom(name)))]),
      );

      assert.deepStrictEqual(
        Type.listToArray(infos).map((info) =>
          Type.atomToString(Type.tupleGet(info, 0)),
        ),
        names,
      );
    });

    it("gives a suspend of a process on another slot as pending until that slot confirms it", async () => {
      adoptSlot(1);

      const suspender = startOn(0);
      const target = startOn(1);
      const suspending = Type.atom("suspending");

      const suspendInfo = (count, pendingCount) =>
        Type.tuple([
          suspending,
          Type.list([
            Type.tuple([
              target.pid,
              Type.integer(count),
              Type.integer(pendingCount),
            ]),
          ]),
        ]);

      const ownInfo = () =>
        runIn(suspender, () =>
          Erlang["process_info/2"](suspender.pid, suspending),
        );

      const options = Type.list([Type.atom("asynchronous")]);

      for (let i = 0; i < 2; ++i) {
        runIn(suspender, () =>
          Erlang_Erts_Internal["suspend_process/2"](target.pid, options),
        );
      }

      assert.deepStrictEqual(ownInfo(), suspendInfo(0, 2));

      await settle(0, 1);
      await settle(1, 0);

      assert.deepStrictEqual(ownInfo(), suspendInfo(2, 0));

      assert.deepStrictEqual(
        await resultOf(startAsking(1, [suspender.pid, suspending])),
        suspendInfo(2, 0),
      );
    });

    it("gives an empty list for the name of a process without one", async () => {
      adoptSlot(1);

      assert.deepStrictEqual(
        await resultOf(
          startAsking(0, [startOn(1).pid, Type.atom("registered_name")]),
        ),
        Type.list(),
      );
    });

    it("comes after the message that the asker has sent", async () => {
      adoptSlot(1);

      const {pid} = startOn(1);

      const process = startAsking(
        0,
        [pid, Type.atom("message_queue_len")],
        () => Scheduler.send(pid, a),
      );

      assert.deepStrictEqual(
        await resultOf(process),
        Type.tuple([Type.atom("message_queue_len"), Type.integer(1)]),
      );
    });

    it("asks a worker and gives its answer", async () => {
      const received = connectWorker(1);
      const pid = remotePid(1);
      const process = startAsking(0, [pid, status]);

      const [{body}] = await receive(received, 1);

      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(body.type, "ask");
      assert.strictEqual(body.op, "processInfo");

      assert.deepStrictEqual(
        body.args.map((arg) => Deserializer.deserialize(arg)),
        [pid, status],
      );

      postFrom(1, {
        type: "answer",
        id: body.id,
        status: "ok",
        content: Serializer.serialize(waiting, "client"),
      });

      assert.deepStrictEqual(await resultOf(process), waiting);
    });

    it("answers a worker that asks", async () => {
      const received = connectWorker(1);
      const {pid} = startOn(0);

      postFrom(1, {
        type: "ask",
        id: 7,
        op: "processInfo",
        args: [pid, status].map((arg) => Serializer.serialize(arg, "client")),
      });

      const [{body}] = await receive(received, 1);

      assert.strictEqual(body.type, "answer");
      assert.strictEqual(body.id, 7);
      assert.strictEqual(body.status, "ok");
      assert.deepStrictEqual(Deserializer.deserialize(body.content), waiting);
    });

    it("gives the root process of another slot as waiting, though it answers", async () => {
      adoptSlot(1);

      const dictionary = Type.atom("dictionary");
      ERTS.processDictionary.put(a, b);

      const items = Type.list([status, Type.tuple([dictionary, a])]);

      assert.deepStrictEqual(
        await resultOf(startAsking(1, [ERTS.INIT_PID, items])),
        Type.list([waiting, Type.tuple([Type.tuple([dictionary, a]), b])]),
      );
    });

    it("gives the root process of another slot as suspended", async () => {
      adoptSlot(1);

      runIn(startOn(0), () =>
        Scheduler.suspend(Scheduler.current(), Scheduler.lookup(ERTS.INIT_PID)),
      );

      assert.deepStrictEqual(
        await resultOf(startAsking(1, [ERTS.INIT_PID, status])),
        Type.tuple([status, Type.atom("suspended")]),
      );
    });

    it("counts a made-up PID of a slot that can't have a process as ended, and asks nobody", () => {
      const ask = sinon.spy(RemoteProcesses, "ask");
      const process = startAsking(0, [remotePid(5), status]);

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, undefinedAtom);

      assert.deepStrictEqual(
        Erlang["process_info/2"](remotePid(5), status),
        undefinedAtom,
      );

      sinon.assert.notCalled(ask);
    });

    it("gives undefined for a PID of a started slot that no process has", async () => {
      adoptSlot(1);

      assert.deepStrictEqual(
        await resultOf(startAsking(0, [remotePid(1, 999), status])),
        undefinedAtom,
      );
    });

    it("checks the items before it asks", async () => {
      const ask = sinon.spy(RemoteProcesses, "ask");
      adoptSlot(1);

      for (const pid of [startOn(1).pid, remotePid(5)]) {
        const error = await failureOf(startAsking(0, [pid, a]));
        assert.deepStrictEqual(error.value, Type.atom("badarg"));
      }

      sinon.assert.notCalled(ask);
    });

    it("raises in the asker for an item that isn't ported, only when the process lives", async () => {
      const reportErrorStub = sinon.stub(globalThis, "reportError");
      adoptSlot(1);

      const target = startOn(1);
      const items = Type.list([status, Type.atom("memory")]);

      for (const item of [Type.atom("memory"), items]) {
        const error = await failureOf(startAsking(0, [target.pid, item]));

        assert.isTrue(error.isUnported);
        assert.include(error.message, "for the :memory item");
      }

      sinon.assert.notCalled(reportErrorStub);
      kill(target);

      assert.deepStrictEqual(
        await resultOf(startAsking(0, [target.pid, items])),
        undefinedAtom,
      );
    });

    it("fails the asker when a value of the dictionary can't be written", async () => {
      adoptSlot(1);

      const {pid} = startOn(1, () =>
        ERTS.processDictionary.put(a, unwritableFun()),
      );

      const item = Type.tuple([Type.atom("dictionary"), a]);
      const error = await failureOf(startAsking(0, [pid, item]));

      assert.instanceOf(error, HologramRuntimeError);

      // The home goes on.
      assert.deepStrictEqual(
        await resultOf(startAsking(0, [pid, status])),
        waiting,
      );
    });

    it("fails the asker when the key can't be written, with nothing posted", async () => {
      const received = connectWorker(1);
      const item = Type.tuple([Type.atom("dictionary"), unwritableFun()]);

      await failureOf(startAsking(0, [remotePid(1), item]));

      assert.deepStrictEqual(await bodiesSoFar(received), []);
    });

    it("raises in code that can't wait, for a process of another slot only", () => {
      adoptSlot(1);

      assert.deepStrictEqual(
        Erlang["process_info/2"](startOn(0).pid, status),
        waiting,
      );

      const {pid} = startOn(1);

      assert.throws(
        () => Erlang["process_info/2"](pid, status),
        /wait for :erlang\.process_info\/2/,
      );
    });
  });

  describe("erlang:cancel_timer/1,2 and erlang:read_timer/1,2", () => {
    const falseTerm = Type.boolean(false);
    const ok = Type.atom("ok");

    const option = (name, value) =>
      Type.tuple([Type.atom(name), Type.boolean(value)]);

    const isAsync = option("async", true);
    const noInfo = option("info", false);

    let clock, startAsking, target;

    // Sets a timer of the slot to the target, which lives on slot 0, and returns its reference.
    const startTimerOn = (slot) =>
      actingFor(slot, () => {
        const ref = ERTS.uniqueReference();
        Scheduler.startTimer(ref, target.pid, a, 100);

        return ref;
      });

    // Starts a process on the slot that calls the port with the args and then waits for messages.
    const startAsyncAsking = (slot, name, ref, ...options) => {
      const key = `${name}/2`;
      let result;

      const process = startOn(slot, () => {
        result = Erlang[key](ref, Type.list(options));
      });

      assert.deepStrictEqual(result, ok);

      return process;
    };

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      startAsking = {
        cancel_timer: [
          askingPort("cancel_timer", 1),
          askingPort("cancel_timer", 2),
        ],
        read_timer: [askingPort("read_timer", 1), askingPort("read_timer", 2)],
      };

      target = startOn(0);
    });

    afterEach(() => {
      Scheduler.reset();
      clock.restore();
    });

    for (const name of ["cancel_timer", "read_timer"]) {
      const timeLeftAfter = name === "cancel_timer" ? null : 100;
      const op = name === "cancel_timer" ? "cancelTimer" : "readTimer";

      describe(name, () => {
        it("answers for a timer of the slot's own without a pause", () => {
          adoptSlot(1);

          for (const slot of [0, 1]) {
            const ref = startTimerOn(slot);
            const process = startAsking[name][0](slot, [ref]);

            assert.strictEqual(process.status, "done");
            assert.deepStrictEqual(process.result, Type.integer(100));
            assert.strictEqual(Scheduler.readTimer(ref), timeLeftAfter);
          }
        });

        for (const [slot, timerSlot] of [
          [0, 1],
          [1, 0],
        ]) {
          it(`asks slot ${timerSlot} from slot ${slot}, both of this thread`, async () => {
            adoptSlot(1);

            for (const args of [[], [Type.list()]]) {
              const ref = startTimerOn(timerSlot);
              const start = startAsking[name][args.length];
              const process = start(slot, [ref, ...args]);

              assert.strictEqual(process.status, "waiting");
              assert.deepStrictEqual(
                await resultOf(process),
                Type.integer(100),
              );
              assert.strictEqual(Scheduler.readTimer(ref), timeLeftAfter);
            }
          });
        }

        it("gives false for a timer of another slot that fired", async () => {
          adoptSlot(1);

          const ref = startTimerOn(1);
          clock.tick(101);

          assert.deepStrictEqual(
            await resultOf(startAsking[name][0](0, [ref])),
            falseTerm,
          );
        });

        it("gives false for a reference of another slot that has no timer", async () => {
          adoptSlot(1);

          assert.deepStrictEqual(
            await resultOf(startAsking[name][0](0, [referenceOf(1)])),
            falseTerm,
          );
        });

        it("asks a worker and gives its answer", async () => {
          const received = connectWorker(1);
          const ref = referenceOf(1);
          const process = startAsking[name][0](0, [ref]);

          const [{body}] = await receive(received, 1);

          assert.strictEqual(process.status, "waiting");
          assert.strictEqual(body.type, "ask");
          assert.strictEqual(body.op, op);

          assert.deepStrictEqual(
            body.args.map((arg) => Deserializer.deserialize(arg)),
            [ref],
          );

          postFrom(1, {
            type: "answer",
            id: body.id,
            status: "ok",
            content: Serializer.serialize(Type.integer(42), "client"),
          });

          assert.deepStrictEqual(await resultOf(process), Type.integer(42));
        });

        it("gives false for a made-up reference of a slot that can't have a process, and asks nobody", () => {
          const ask = sinon.spy(RemoteProcesses, "ask");
          const post = sinon.spy(Threads, "post");
          const ref = referenceOf(5);

          assert.deepStrictEqual(
            startAsking[name][0](0, [ref]).result,
            falseTerm,
          );

          assert.deepStrictEqual(Erlang[`${name}/1`](ref), falseTerm);

          const process = startAsyncAsking(0, name, ref, isAsync);

          assert.deepStrictEqual(process.mailbox.toArray(), [
            Type.tuple([Type.atom(name), ref, falseTerm]),
          ]);

          sinon.assert.notCalled(ask);
          sinon.assert.notCalled(post);
        });

        it("has the other slot send the result with the async option, without waiting", async () => {
          adoptSlot(1);

          for (const [slot, timerSlot] of [
            [0, 1],
            [1, 0],
          ]) {
            const ref = startTimerOn(timerSlot);
            const process = startAsyncAsking(slot, name, ref, isAsync);

            assert.deepStrictEqual(process.mailbox.toArray(), []);
            await waitUntil(() => process.mailbox.length === 1);

            assert.deepStrictEqual(process.mailbox.toArray(), [
              Type.tuple([Type.atom(name), ref, Type.integer(100)]),
            ]);

            assert.strictEqual(Scheduler.readTimer(ref), timeLeftAfter);
          }
        });

        it("posts to a worker with the async option", async () => {
          const received = connectWorker(1);
          const ref = referenceOf(1);
          const process = startAsyncAsking(0, name, ref, isAsync);

          assert.deepStrictEqual(await bodiesSoFar(received), [
            {
              type: "timerRequest",
              from: process.id,
              hasInfo: true,
              isCancel: name === "cancel_timer",
              ref: Serializer.serialize(ref, "client"),
            },
          ]);
        });

        it("answers the request of a worker with a message", async () => {
          const received = connectWorker(1);
          const ref = startTimerOn(0);
          const from = ProcessNumber.encode(1, 1, 3);

          postFrom(1, {
            type: "timerRequest",
            from: from,
            hasInfo: true,
            isCancel: name === "cancel_timer",
            ref: Serializer.serialize(ref, "client"),
          });

          const [{body}] = await receive(received, 1);

          assert.strictEqual(body.type, "message");
          assert.strictEqual(body.number, from);

          assert.deepStrictEqual(
            Deserializer.deserialize(body.message),
            Type.tuple([Type.atom(name), ref, Type.integer(100)]),
          );
        });

        it("raises in code that can't wait, for a timer of another slot only", () => {
          adoptSlot(1);

          assert.deepStrictEqual(
            Erlang[`${name}/1`](startTimerOn(0)),
            Type.integer(100),
          );

          const ref = startTimerOn(1);

          assert.throws(
            () => Erlang[`${name}/1`](ref),
            new RegExp(`wait for :erlang\\.${name}/1`),
          );

          assert.throws(
            () => Erlang[`${name}/2`](ref, Type.list()),
            new RegExp(`wait for :erlang\\.${name}/2`),
          );

          assert.strictEqual(Scheduler.readTimer(ref), 100);
        });
      });
    }

    it("leave the result out with the info option", async () => {
      adoptSlot(1);

      const ref = startTimerOn(1);

      const process = startAsking.cancel_timer[1](0, [
        ref,
        Type.list([noInfo]),
      ]);

      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(Scheduler.readTimer(ref), 100);
      assert.deepStrictEqual(await resultOf(process), ok);
      assert.isNull(Scheduler.readTimer(ref));
    });

    it("send no message with the async option and no info", async () => {
      adoptSlot(1);

      const ref = startTimerOn(1);
      const process = startAsyncAsking(0, "cancel_timer", ref, isAsync, noInfo);

      assert.strictEqual(Scheduler.readTimer(ref), 100);
      await settle(0, 1);
      await settle(1, 0);

      assert.isNull(Scheduler.readTimer(ref));
      assert.deepStrictEqual(process.mailbox.toArray(), []);
    });

    it("tell the home of the process that the timer was for, from the slot of the timer", async () => {
      adoptSlot(1);
      target = startOn(0);

      const ref = startTimerOn(1);
      await settle(1, 0);
      assert.strictEqual(target.remoteTimers.size, 1);

      await resultOf(startAsking.cancel_timer[0](0, [ref]));
      await settle(1, 0);

      assert.strictEqual(target.remoteTimers.size, 0);
      assert.strictEqual(clock.countTimers(), 0);
    });
  });

  describe("links and exit signals", () => {
    const killAtom = Type.atom("kill");
    const killed = Type.atom("killed");
    const noproc = Type.atom("noproc");
    const normal = Type.atom("normal");

    const exitMessage = (pid, reason) =>
      Type.tuple([Type.atom("EXIT"), pid, reason]);

    const startTrapping = (slot) => {
      const process = startOn(slot);
      process.trapExit = true;

      return process;
    };

    const exitFrom = (process, dest, reason) =>
      runIn(process, () => Erlang["exit/2"](dest, reason));

    const linkFrom = (process, pid) =>
      runIn(process, () => Erlang["link/1"](pid));

    const unlinkFrom = (process, pid) =>
      runIn(process, () => Erlang["unlink/1"](pid));

    const linksOf = (process) =>
      Type.listToArray(
        Type.tupleGet(
          Erlang["_process_info/3"](process.pid, Type.atom("links"), false),
          1,
        ),
      );

    // Ends the process with the reason of its own code.
    const end = (process, reason) =>
      runIn(process, () => Erlang["exit/1"](reason));

    describe("with a process of a worker", () => {
      let process, received, remote, remoteNumber;

      beforeEach(() => {
        received = connectWorker(1);
        process = startOn(0);
        remote = remotePid(1);
        remoteNumber = ProcessNumber.encode(1, 1, 3);
      });

      const fromRemote = async (type, fields = {}) => {
        postFrom(1, {
          type: type,
          number: process.id,
          from: remoteNumber,
          ...fields,
        });

        await settleFrom(1);
      };

      const linkExit = (reason) =>
        fromRemote("linkExit", {
          reason: Serializer.serialize(reason, "client"),
        });

      const bodies = async (count) =>
        (await receive(received, count)).map(({body}) => body);

      const reasonOf = ({reason}) => Deserializer.deserialize(reason);

      it("link/1 puts the link in place and tells the other side once", async () => {
        linkFrom(process, remote);
        linkFrom(process, remote);

        assert.deepStrictEqual(linksOf(process), [remote]);

        assert.deepStrictEqual(await bodiesSoFar(received), [
          {type: "link", number: remoteNumber, from: process.id},
        ]);
      });

      it("link/2 sets the priority option anew on each call", () => {
        const priority = Type.list([Type.atom("priority")]);
        const key = Type.encodeMapKey(remote);

        runIn(process, () => Erlang["link/2"](remote, priority));
        assert.isTrue(process.links.get(key).priority);

        linkFrom(process, remote);
        assert.isFalse(process.links.get(key).priority);
      });

      it("link/1 gives noproc at once for a PID that no process can have", async () => {
        process.trapExit = true;
        const pid = remotePid(9);

        linkFrom(process, pid);

        assert.deepStrictEqual(process.mailbox.toArray(), [
          exitMessage(pid, noproc),
        ]);

        assert.lengthOf(await bodiesSoFar(received), 0);
      });

      it("the other side's link puts a link in place", async () => {
        await fromRemote("link");

        assert.deepStrictEqual(
          [...process.links.values()],
          [{pid: remote, priority: false, unlinkId: null, relinkedId: null}],
        );
      });

      it("the other side's link leaves the priority option of one that is there", async () => {
        Scheduler.linkPid(process, remote, true);
        await fromRemote("link");

        const [link] = process.links.values();
        assert.isTrue(link.priority);
      });

      it("the link of a process to one that has ended is answered with noproc", async () => {
        kill(process);
        await fromRemote("link");

        const [body] = await bodies(1);

        assert.strictEqual(body.type, "linkExit");
        assert.strictEqual(body.number, remoteNumber);
        assert.strictEqual(body.from, process.id);
        assert.deepStrictEqual(reasonOf(body), noproc);
      });

      it("the end sends the exit signal after the link request and the messages", async () => {
        runIn(process, () => {
          Erlang["link/1"](remote);
          Scheduler.send(remote, a);
          Erlang["exit/1"](b);
        });

        const all = await bodies(3);

        assert.deepStrictEqual(
          all.map(({type}) => type),
          ["link", "message", "linkExit"],
        );

        assert.strictEqual(all[2].number, remoteNumber);
        assert.strictEqual(all[2].from, process.id);
        assert.deepStrictEqual(reasonOf(all[2]), b);
      });

      it("the end sends nothing through a link that is being unlinked", async () => {
        linkFrom(process, remote);
        unlinkFrom(process, remote);
        kill(process);

        const all = await bodiesSoFar(received);
        assert.deepStrictEqual(
          all.map(({type}) => type),
          ["link", "unlink"],
        );
      });

      it("the end inspects a reason that can't be written", async () => {
        sinon.stub(Interpreter, "inspect").returns("my text");
        linkFrom(process, remote);
        end(process, unwritableFun());

        const all = await bodies(2);
        assert.deepStrictEqual(reasonOf(all[1]), Type.bitstring("my text"));
      });

      it("the end sends nothing in a process's close, only in the delivery", async () => {
        linkFrom(process, remote);
        const order = [];

        process.onEnd = () => order.push("closed");

        sinon
          .stub(RemoteProcesses, "sendLinkExit")
          .callsFake(() => order.push("sent"));

        kill(process);

        assert.deepStrictEqual(order, ["closed", "sent"]);
      });

      it("an exit signal ends the process with the reason, and takes the link away", async () => {
        linkFrom(process, remote);
        await linkExit(a);

        assert.deepStrictEqual(process.exitReason, a);
      });

      it("a normal exit signal leaves the process, without the link", async () => {
        linkFrom(process, remote);
        await linkExit(normal);

        assert.isNull(process.exitReason);
        assert.strictEqual(process.links.size, 0);
      });

      it("a kill through the link isn't killed", async () => {
        linkFrom(process, remote);
        await linkExit(killAtom);

        assert.deepStrictEqual(process.exitReason, killAtom);
      });

      it("a process that traps exits gets a message, ahead with the priority option", async () => {
        process.trapExit = true;
        Scheduler.linkPid(process, remote, true);
        Scheduler.send(process.pid, b);
        await linkExit(a);

        assert.deepStrictEqual(process.mailbox.toArray(), [
          exitMessage(remote, a),
          b,
        ]);
      });

      it("an exit signal without a link is dropped", async () => {
        await linkExit(a);

        assert.isNull(process.exitReason);
      });

      it("an exit signal whose reason can't be read gives the text of the error", async () => {
        linkFrom(process, remote);
        await linkExit(Type.pid("a\x7Fb@host", [1, 2, 3]));

        assert.isTrue(Type.isBinary(process.exitReason));
      });

      it("unlink/1 takes the link out at once, and drops an exit signal on its way", async () => {
        linkFrom(process, remote);
        unlinkFrom(process, remote);

        assert.deepStrictEqual(linksOf(process), []);

        await linkExit(a);
        assert.isNull(process.exitReason);

        const all = await bodies(2);
        assert.strictEqual(all[1].type, "unlink");

        await fromRemote("unlinkAnswer", {id: all[1].id});
        assert.strictEqual(process.links.size, 0);
      });

      it("unlink/1 sends nothing without a link, or twice", async () => {
        unlinkFrom(process, remote);
        linkFrom(process, remote);
        unlinkFrom(process, remote);
        unlinkFrom(process, remote);

        const all = await bodiesSoFar(received);
        assert.deepStrictEqual(
          all.map(({type}) => type),
          ["link", "unlink"],
        );
      });

      it("a link made during an unlink stays when the late answer comes", async () => {
        linkFrom(process, remote);
        unlinkFrom(process, remote);
        linkFrom(process, remote);

        const all = await bodies(3);
        assert.deepStrictEqual(
          all.map(({type}) => type),
          ["link", "unlink", "link"],
        );

        await fromRemote("unlinkAnswer", {id: all[1].id});
        assert.deepStrictEqual(linksOf(process), [remote]);

        await linkExit(a);
        assert.deepStrictEqual(process.exitReason, a);
      });

      it("a link made during an unlink outlives the exit signal of the old one", async () => {
        linkFrom(process, remote);
        unlinkFrom(process, remote);
        linkFrom(process, remote);
        linkFrom(process, remote);

        const all = await bodies(3);

        // The other side sent it before it got the unlink.
        await linkExit(Type.atom("normal"));
        assert.deepStrictEqual(linksOf(process), [remote]);

        await fromRemote("unlinkAnswer", {id: all[1].id});
        await linkExit(Type.atom("noproc"));

        assert.deepStrictEqual(process.exitReason, Type.atom("noproc"));
      });

      it("the answer to an earlier unlink doesn't end a later one", async () => {
        linkFrom(process, remote);
        unlinkFrom(process, remote);
        linkFrom(process, remote);
        unlinkFrom(process, remote);

        const all = await bodies(4);

        await fromRemote("unlinkAnswer", {id: all[1].id});
        assert.strictEqual(process.links.size, 1);

        await fromRemote("unlinkAnswer", {id: all[3].id});
        assert.strictEqual(process.links.size, 0);
      });

      it("the other side's unlink takes the link away and is answered", async () => {
        linkFrom(process, remote);
        await fromRemote("unlink", {id: 7});

        assert.strictEqual(process.links.size, 0);

        assert.deepStrictEqual((await bodies(2))[1], {
          type: "unlinkAnswer",
          number: remoteNumber,
          from: process.id,
          id: 7,
        });
      });

      it("the unlink of a process that has ended is answered too", async () => {
        kill(process);
        await fromRemote("unlink", {id: 7});

        assert.deepStrictEqual(bodyTypes(await receive(received, 1)), [
          "unlinkAnswer",
        ]);
      });

      it("the other side's unlink and link during an unlink change nothing here", async () => {
        linkFrom(process, remote);
        unlinkFrom(process, remote);

        await fromRemote("unlink", {id: 7});
        await fromRemote("link");

        assert.deepStrictEqual(linksOf(process), []);

        const all = await bodies(3);
        await fromRemote("unlinkAnswer", {id: all[1].id});
        assert.strictEqual(process.links.size, 0);
      });

      it("exit/2 sends the reason and the kind", async () => {
        exitFrom(process, remote, a);

        runIn(process, () => Erlang["exit_signal/2"](remote, normal));

        const all = await bodies(2);

        assert.deepStrictEqual(
          all.map(({from, kind, number, type}) => ({from, kind, number, type})),
          ["exit", "signal"].map((kind) => ({
            from: process.id,
            kind: kind,
            number: remoteNumber,
            type: "exit",
          })),
        );

        assert.deepStrictEqual(all.map(reasonOf), [a, normal]);
      });

      it("exit/2 inspects a reason that can't be written", async () => {
        sinon.stub(Interpreter, "inspect").returns("my text");
        exitFrom(process, remote, unwritableFun());

        const [body] = await bodies(1);
        assert.deepStrictEqual(reasonOf(body), Type.bitstring("my text"));
      });

      it("exit/2 drops a signal to a PID that no process can have", async () => {
        exitFrom(process, remotePid(9), a);

        assert.lengthOf(await bodiesSoFar(received), 0);
      });

      it("an exit signal that arrives for a process that has ended is dropped", async () => {
        const reportErrorStub = sinon.stub(globalThis, "reportError");
        kill(process);

        await fromRemote("exit", {
          kind: "exit",
          reason: Serializer.serialize(a, "client"),
        });

        sinon.assert.notCalled(reportErrorStub);
      });

      for (const type of ["exit", "linkExit"]) {
        it(`the root process logs and ignores an arriving signal of type ${type}`, async () => {
          const consoleError = sinon.stub(console, "error");
          const reportErrorStub = sinon.stub(globalThis, "reportError");
          const root = Scheduler.current();
          process = root;

          Scheduler.linkPid(root, remote);

          await fromRemote(type, {
            kind: "exit",
            reason: Serializer.serialize(a, "client"),
          });

          sinon.assert.calledOnce(consoleError);
          sinon.assert.notCalled(reportErrorStub);
          assert.isNull(root.exitReason);
        });
      }

      it("the root process logs the PID of the process that an arriving signal ended", async () => {
        const consoleError = sinon.stub(console, "error");
        Scheduler.link(process, Scheduler.current());
        linkFrom(process, remote);
        await linkExit(a);

        assert.deepStrictEqual(process.exitReason, a);

        sinon.assert.calledOnceWithMatch(
          consoleError,
          "ignored an exit signal from #PID<0.3.0>",
        );
      });

      it("the root process logs and ignores an arriving signal to its alias", async () => {
        const consoleError = sinon.stub(console, "error");
        const reportErrorStub = sinon.stub(globalThis, "reportError");
        const ref = Erlang["alias/1"](Type.list());

        await fromRemote("aliasExit", {
          ref: Serializer.serialize(ref, "client"),
          reason: Serializer.serialize(a, "client"),
          isPriority: false,
        });

        sinon.assert.calledOnce(consoleError);
        sinon.assert.notCalled(reportErrorStub);
        assert.isNull(Scheduler.current().exitReason);
      });

      it("exit/2 from code that a delivery runs goes out after the signals before it", async () => {
        const reason = unwritableFun();
        const otherPid = remotePid(1, 4);

        sinon.stub(Interpreter, "inspect").callsFake(() => {
          Erlang["exit/2"](otherPid, b);
          return "my text";
        });

        linkFrom(process, remote);
        Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

        const all = await bodies(3);

        assert.deepStrictEqual(
          all.map(({type}) => type),
          ["link", "linkExit", "exit"],
        );

        assert.deepStrictEqual(all.slice(1).map(reasonOf), [
          Type.bitstring("my text"),
          b,
        ]);
      });

      it("raises for a link of a process that has ended, with nothing sent", async () => {
        kill(process);
        const message = "can't link a process that has ended";

        assert.throws(() => Scheduler.linkPid(process, remote), message);

        sinon.stub(Scheduler, "current").returns(process);

        assert.throws(
          () => spawnOn(1, entry, {link: {isPriority: false}}),
          message,
        );

        assert.lengthOf(await bodiesSoFar(received), 0);
      });

      it("a reset drops the links to other slots", async () => {
        linkFrom(process, remote);
        Scheduler.reset();

        assert.strictEqual(process.links.size, 0);
      });
    });

    describe("link/1,2 in code that can wait", () => {
      const originalPorts = {
        "link/1": Erlang["link/1"],
        "link/2": Erlang["link/2"],
      };

      const priority = Type.list([Type.atom("priority")]);
      const ok = Type.boolean(true);

      let link1, link2;

      beforeEach(() => {
        adoptSlot(1);

        // The page's bundle defines the ports like this.
        [link1, link2] = [1, 2].map((arity) =>
          Interpreter.defineAskingPort(
            "erlang",
            "link",
            arity,
            originalPorts[`link/${arity}`],
          ),
        );
      });

      afterEach(() => {
        Object.assign(Erlang, originalPorts);
        globalThis.Hologram.config.stacktraces = false;
      });

      // Starts a process that lives on the slot, calls fun, and links itself with the args. It waits
      // after that, with what the port returned in linked.result.
      const startLinking = (slot, args, fun = () => {}) => {
        const linked = {result: null};

        const process = actingFor(slot, () =>
          Scheduler.spawn(() => {
            fun();

            Scheduler.state.stack.push((stack) => {
              linked.result = Scheduler.state.x[0];
              return Scheduler.pause(() => stack.pop());
            });

            return (args.length === 1 ? link1 : link2).entry;
          }, args),
        );

        Scheduler.run();

        return {linked, process};
      };

      // Has the process, which startOn() has started, take the steps, link (l) or unlink (u) without a wait,
      // and then link itself to the one with the PID in code that can wait.
      const linkAfterSteps = (process, pid, steps) => {
        const linked = {result: null};

        process.stack.push(() => {
          linked.result = Scheduler.state.x[0];
          return Scheduler.pause((stack) => stack.pop());
        });

        process.next = () => {
          takeSteps(pid, steps);
          Scheduler.state.x[0] = pid;

          return link1.entry;
        };

        Scheduler.resume(process);
        Scheduler.run();

        return linked;
      };

      const takeSteps = (pid, steps) => {
        for (const step of steps) {
          (step === "l" ? originalPorts["link/1"] : Erlang["unlink/1"])(pid);
        }
      };

      const trapExits = () => {
        Scheduler.current().trapExit = true;
      };

      const settleBoth = async () => {
        for (let i = 0; i < 3; ++i) {
          await settle(0, 1);
          await settle(1, 0);
        }

        // A process that an answer woke has run then.
        await waitForEventLoop();
      };

      const assertNoprocError = (process) => {
        const {error} = process;

        assert.strictEqual(process.status, "failed");
        assert.instanceOf(error, HologramBoxedError);
        assert.deepStrictEqual(error.kind, Type.atom("error"));
        assert.deepStrictEqual(error.value, noproc);
      };

      it("links processes of one slot without asking", () => {
        const ask = sinon.spy(RemoteProcesses, "ask");

        for (const slot of [0, 1]) {
          const target = startOn(slot);
          const {linked, process} = startLinking(slot, [target.pid]);

          assert.deepStrictEqual(linked.result, ok);
          assert.deepStrictEqual(linksOf(process), [target.pid]);
          assert.deepStrictEqual(linksOf(target), [process.pid]);
        }

        sinon.assert.notCalled(ask);
      });

      for (const [slot, targetSlot] of [
        [0, 1],
        [1, 0],
      ]) {
        it(`waits until slot ${targetSlot} has linked the process to one of slot ${slot}`, async () => {
          const target = startOn(targetSlot);
          const {linked, process} = startLinking(slot, [target.pid, priority]);

          assert.strictEqual(process.status, "waiting");
          assert.isNull(linked.result);
          assert.isNull(target.links);

          await waitUntil(() => linked.result !== null);

          assert.deepStrictEqual(linked.result, ok);
          assert.deepStrictEqual(linksOf(process), [target.pid]);
          assert.deepStrictEqual(linksOf(target), [process.pid]);
          assert.isTrue([...process.links.values()][0].priority);
          assert.isFalse([...target.links.values()][0].priority);
        });
      }

      it("raises noproc for an ended process, with the link gone", async () => {
        sinon.stub(console, "error");

        const target = startOn(1);
        kill(target);

        const sendLinkExit = sinon.spy(RemoteProcesses, "sendLinkExit");
        let linksAtRaise = null;

        const process = actingFor(0, () =>
          Scheduler.spawn(() => {
            const catcher = (_stack, _label, thrown) => {
              linksAtRaise = Scheduler.current().links.size;
              throw thrown;
            };

            catcher.catches = true;
            Scheduler.state.stack.push(catcher, 0);

            return link1.entry;
          }, [target.pid]),
        );

        Scheduler.run();
        await waitUntil(() => process.exitReason !== null);

        assertNoprocError(process);
        assert.strictEqual(linksAtRaise, 0);
        sinon.assert.notCalled(sendLinkExit);
      });

      it("raises noproc for a PID of a started slot that no process has", async () => {
        sinon.stub(console, "error");

        const {process} = startLinking(0, [remotePid(1, 999)]);
        await waitUntil(() => process.exitReason !== null);

        assertNoprocError(process);
      });

      it("raises noproc at once for a PID of a slot that can't have a process", () => {
        sinon.stub(console, "error");

        const ask = sinon.spy(RemoteProcesses, "ask");
        const {process} = startLinking(0, [remotePid(5)]);

        assertNoprocError(process);
        sinon.assert.notCalled(ask);
      });

      it("raises noproc with the same stacktrace as for an ended process of the slot's own", async () => {
        sinon.stub(console, "error");
        globalThis.Hologram.config.stacktraces = true;

        for (const options of [[], [priority]]) {
          const [local, remote] = [0, 1].map((slot) => startOn(slot));
          [local, remote].forEach(kill);

          const [frames1, frames2] = await Promise.all(
            [local, remote].map(async ({pid}) => {
              const {process} = startLinking(0, [pid, ...options]);
              await waitUntil(() => process.exitReason !== null);
              assertNoprocError(process);

              const [top, ...rest] = process.error.stacktrace;
              const {arityOrArgs, ...frame} = top;

              assert.deepStrictEqual(arityOrArgs, Type.list([pid, ...options]));

              return [frame, ...rest];
            }),
          );

          assert.strictEqual(frames1[0].function, "link");
          assert.deepStrictEqual(frames2, frames1);
        }
      });

      it("gives a process that traps exits a noproc signal without a wait", async () => {
        const ask = sinon.spy(RemoteProcesses, "ask");
        const target = startOn(1);
        kill(target);

        const {linked, process} = startLinking(0, [target.pid], trapExits);
        assert.deepStrictEqual(linked.result, ok);

        await settleBoth();

        assert.deepStrictEqual(process.mailbox.toArray(), [
          exitMessage(target.pid, noproc),
        ]);

        assert.strictEqual(process.links.size, 0);
        sinon.assert.notCalled(ask);
      });

      it("doesn't ask when the two are linked already, and sets the priority option", async () => {
        const target = startOn(1);

        const {linked, process} = startLinking(0, [target.pid, priority], () =>
          originalPorts["link/1"](target.pid),
        );

        assert.deepStrictEqual(linked.result, ok);
        assert.isTrue([...process.links.values()][0].priority);

        await settleBoth();
        assert.deepStrictEqual(linksOf(target), [process.pid]);
      });

      it("asks again after an unlink, whose late answer leaves the new link", async () => {
        const target = startOn(1);

        const {linked, process} = startLinking(0, [target.pid], () => {
          originalPorts["link/1"](target.pid);
          Erlang["unlink/1"](target.pid);
        });

        assert.isNull(linked.result);
        await settleBoth();

        assert.deepStrictEqual(linked.result, ok);
        assert.deepStrictEqual(linksOf(process), [target.pid]);
        assert.deepStrictEqual(linksOf(target), [process.pid]);
        assert.isNull([...process.links.values()][0].relinkedId);
      });

      it("the end of the caller while it waits reaches the other side", async () => {
        const target = startOn(1);
        const {linked, process} = startLinking(0, [target.pid]);

        kill(process);
        await settleBoth();

        assert.isNull(linked.result);
        assert.deepStrictEqual(target.exitReason, killed);
      });

      it("the end of the caller while it waits for an ended process changes nothing", async () => {
        const reportErrorStub = sinon.stub(globalThis, "reportError");
        const target = startOn(1);
        kill(target);

        const {process} = startLinking(0, [target.pid]);
        kill(process);
        await settleBoth();

        assert.deepStrictEqual(process.exitReason, killed);
        sinon.assert.notCalled(reportErrorStub);
      });

      it("the end of the other side right after the link ends the caller", async () => {
        const target = startOn(1);
        const {process} = startLinking(0, [target.pid]);

        await waitUntil(() => target.links !== null);
        end(target, a);
        await settleBoth();

        assert.deepStrictEqual(process.exitReason, a);
      });

      it("the other side's own link and normal end before the ask give noproc", async () => {
        sinon.stub(console, "error");

        const target = startOn(1);
        const {process} = startLinking(0, [target.pid]);

        // Before the ask arrives.
        runIn(target, () => {
          originalPorts["link/1"](process.pid);
          Erlang["exit/1"](normal);
        });

        await waitUntil(() => process.exitReason !== null);

        assertNoprocError(process);
      });

      it("both sides agree when links and unlinks cross the ask", async () => {
        for (const isLinkedBefore of [false, true]) {
          for (const steps1 of ["", "u", "lu", "ulu"]) {
            for (const steps2 of ["", "l", "u", "lu", "ul", "ulu", "ulul"]) {
              const text = `linked before: ${isLinkedBefore}, ${steps1} and ${steps2}`;
              const process1 = startOn(0);
              const process2 = startOn(1);

              if (isLinkedBefore) {
                runIn(process1, () => takeSteps(process2.pid, "l"));
                await settleBoth();
              }

              const linked = linkAfterSteps(process1, process2.pid, steps1);
              runIn(process2, () => takeSteps(process1.pid, steps2));
              await settleBoth();

              assert.deepStrictEqual(linked.result, ok, text);

              const sizes = [process1, process2].map(
                ({links}) => links?.size ?? 0,
              );

              assert.strictEqual(sizes[0], sizes[1], text);

              // The outcome is sure when the other side hasn't unlinked last.
              if (!steps2.endsWith("u")) {
                assert.strictEqual(sizes[0], 1, text);
              }
            }
          }
        }
      });

      it("the caller ends once when its links and unlinks cross the other side's end", async () => {
        sinon.stub(console, "error");

        for (const isLinkedBefore of [false, true]) {
          for (const isLinkedBack of [false, true]) {
            for (const steps of ["", "u", "lu", "ulu"]) {
              const text = `linked before: ${isLinkedBefore}, linked back: ${isLinkedBack}, ${steps}`;
              const process = startOn(0);
              const ending = startOn(1);

              if (isLinkedBefore) {
                runIn(process, () => takeSteps(ending.pid, "l"));
                await settleBoth();
              }

              if (isLinkedBack) {
                runIn(ending, () => takeSteps(process.pid, "l"));
              }

              kill(ending);
              linkAfterSteps(process, ending.pid, steps);
              await settleBoth();

              // Otherwise the exit signal of the link that the other side knew of can come first.
              if (!isLinkedBack && !(isLinkedBefore && steps === "")) {
                assertNoprocError(process);
              }

              assert.isNotNull(process.exitReason, text);
              assert.isNull(process.links, text);
            }
          }
        }
      });

      it("asks a worker", async () => {
        const received = connectWorker(2);
        const pid = remotePid(2);
        const {linked, process} = startLinking(0, [pid]);

        const [{body}] = await receive(received, 1);
        assert.strictEqual(body.type, "ask");
        assert.strictEqual(body.op, "link");

        assert.deepStrictEqual(
          body.args.map((arg) => Deserializer.deserialize(arg)),
          [pid, process.pid],
        );

        postFrom(2, {
          type: "answer",
          id: body.id,
          status: "ok",
          content: Serializer.serialize(ok, "client"),
        });

        await waitUntil(() => linked.result !== null);
        assert.deepStrictEqual(linksOf(process), [pid]);
      });

      it("gives an exit signal in code that can't wait", async () => {
        const target = startOn(1);
        kill(target);

        const process = startOn(0);
        assert.deepStrictEqual(
          runIn(process, () => link1(target.pid)),
          ok,
        );

        await settleBoth();
        assert.deepStrictEqual(process.exitReason, noproc);
      });
    });

    describe("with a process of an adopted slot", () => {
      beforeEach(() => adoptSlot(1));

      // Everything that the two slots have sent, and what that has made them send, has arrived then.
      const settleAll = async () => {
        for (let i = 0; i < 3; ++i) {
          await settle(0, 1);
          await settle(1, 0);
        }
      };

      it("both sides have the link, and unlink/1 takes both away", async () => {
        const process1 = startOn(0);
        const process2 = startOn(1);

        linkFrom(process1, process2.pid);
        await settleAll();

        assert.deepStrictEqual(linksOf(process1), [process2.pid]);
        assert.deepStrictEqual(linksOf(process2), [process1.pid]);

        unlinkFrom(process2, process1.pid);
        await settleAll();

        assert.strictEqual(process1.links.size, 0);
        assert.strictEqual(process2.links.size, 0);

        kill(process1);
        await settleAll();
        assert.isNull(process2.exitReason);
      });

      it("a link made again while the other side ends gives noproc", async () => {
        const process = startTrapping(0);
        const ending = startOn(1);
        linkFrom(process, ending.pid);
        await settleAll();

        kill(ending);
        unlinkFrom(process, ending.pid);
        linkFrom(process, ending.pid);
        await settleAll();

        assert.deepStrictEqual(process.mailbox.toArray(), [
          exitMessage(ending.pid, Type.atom("noproc")),
        ]);

        assert.strictEqual(process.links.size, 0);
      });

      it("both sides agree when unlinks and links cross", async () => {
        // Each step is what the two do before anything arrives: link (l) or unlink (u), in order.
        const choices = ["", "l", "u", "lu", "ul", "ulu", "ulul"];

        for (const isLinkedBefore of [false, true]) {
          for (const steps1 of choices) {
            for (const steps2 of choices) {
              const process1 = startOn(0);
              const process2 = startOn(1);

              if (isLinkedBefore) {
                linkFrom(process1, process2.pid);
                await settleAll();
              }

              const act = (process, other, steps) => {
                for (const step of steps) {
                  (step === "l" ? linkFrom : unlinkFrom)(process, other.pid);
                }
              };

              act(process1, process2, steps1);
              act(process2, process1, steps2);
              await settleAll();

              const sizes = [process1, process2].map(
                ({links}) => links?.size ?? 0,
              );

              const text = `linked before: ${isLinkedBefore}, ${steps1} and ${steps2}`;
              assert.strictEqual(sizes[0], sizes[1], text);

              // The outcome is sure when the sides that did something did the same last.
              const last = new Set(
                [steps1, steps2]
                  .filter((steps) => steps !== "")
                  .map((steps) => steps.at(-1)),
              );

              if (last.size < 2) {
                const isLinked =
                  last.size === 0 ? isLinkedBefore : last.has("l");

                assert.strictEqual(sizes[0], isLinked ? 1 : 0, text);
              }
            }
          }
        }
      });

      it("the last link gives one exit signal when links and unlinks cross the other side's end", async () => {
        // Each step is what the process does before anything arrives: link (l) or unlink (u), in order.
        for (const isLinkedBefore of [false, true]) {
          for (const isLinkedBack of [false, true]) {
            for (const steps of ["", "l", "u", "lu", "ul", "lul", "ulul"]) {
              const process = startTrapping(0);
              const ending = startOn(1);

              if (isLinkedBefore) {
                linkFrom(process, ending.pid);
                await settleAll();
              }

              if (isLinkedBack) {
                linkFrom(ending, process.pid);
              }

              kill(ending);

              for (const step of steps) {
                (step === "l" ? linkFrom : unlinkFrom)(process, ending.pid);
              }

              await settleAll();

              const isLinked =
                steps === ""
                  ? isLinkedBefore || isLinkedBack
                  : steps.endsWith("l");

              const text = `linked before: ${isLinkedBefore}, linked back: ${isLinkedBack}, ${steps}`;
              const count = process.mailbox.toArray().length;

              assert.strictEqual(process.links?.size ?? 0, 0, text);

              if (isLinked) {
                assert.strictEqual(count, 1, text);
              } else if (!isLinkedBack) {
                assert.strictEqual(count, 0, text);
              }
            }
          }
        }
      });

      it("a message sent before the end comes before the exit signal", async () => {
        const process = startTrapping(0);
        const ending = startOn(1);
        linkFrom(ending, process.pid);

        runIn(ending, () => {
          Scheduler.send(process.pid, a);
          Erlang["exit/1"](b);
        });

        // Nothing goes past the channel.
        assert.deepStrictEqual(process.mailbox.toArray(), []);

        await settleAll();

        assert.deepStrictEqual(process.mailbox.toArray(), [
          a,
          exitMessage(ending.pid, b),
        ]);
      });

      it("a message sent before the end comes before the exit signal at a worker too", async () => {
        const received = connectWorker(2, 1);
        const ending = startOn(1);

        runIn(ending, () => {
          Erlang["link/1"](remotePid(2));
          Scheduler.send(remotePid(2), a);
          Erlang["exit/1"](b);
        });

        assert.deepStrictEqual(bodyTypes(await receive(received, 3)), [
          "link",
          "message",
          "linkExit",
        ]);
      });

      it("exit/2 comes after a message sent before it, at a worker too", async () => {
        const received = connectWorker(2, 1);
        const process = startOn(1);

        runIn(process, () => {
          Scheduler.send(remotePid(2), a);
          Erlang["exit/2"](remotePid(2), b);
        });

        assert.deepStrictEqual(bodyTypes(await receive(received, 2)), [
          "message",
          "exit",
        ]);
      });

      it("a chain that leaves the slot and comes back goes down", async () => {
        const process1 = startOn(0);
        const process2 = startOn(1);
        const process3 = startOn(0);
        const process4 = startTrapping(0);
        linkFrom(process1, process2.pid);
        linkFrom(process2, process3.pid);
        linkFrom(process3, process4.pid);
        await settleAll();

        end(process1, a);
        await settleAll();

        assert.deepStrictEqual(process2.exitReason, a);
        assert.deepStrictEqual(process3.exitReason, a);

        assert.deepStrictEqual(process4.mailbox.toArray(), [
          exitMessage(process3.pid, a),
        ]);
      });

      it("link/1 to a process that has ended gives noproc, also without trapping exits", async () => {
        const ended = startOn(1);
        kill(ended);
        const process = startOn(0);
        const trapping = startTrapping(0);

        linkFrom(process, ended.pid);
        linkFrom(trapping, ended.pid);
        await settleAll();

        assert.deepStrictEqual(process.exitReason, noproc);

        assert.deepStrictEqual(trapping.mailbox.toArray(), [
          exitMessage(ended.pid, noproc),
        ]);

        assert.strictEqual(trapping.links.size, 0);
      });

      it("link/1 to a process whose exit signal is on its way gives that one alone", async () => {
        const process = startTrapping(0);
        const ending = startOn(1);
        linkFrom(process, ending.pid);
        await settleAll();

        end(ending, a);
        linkFrom(process, ending.pid);
        await settleAll();

        assert.deepStrictEqual(process.mailbox.toArray(), [
          exitMessage(ending.pid, a),
        ]);
      });

      it("unlink/1 drops an exit signal that is on its way", async () => {
        const process = startTrapping(0);
        const ending = startOn(1);
        linkFrom(process, ending.pid);
        await settleAll();

        end(ending, a);
        unlinkFrom(process, ending.pid);
        await settleAll();

        assert.deepStrictEqual(process.mailbox.toArray(), []);
        assert.strictEqual(process.links.size, 0);
      });

      it("a spawned process that ends at once sends its exit signal to the spawner", async () => {
        const parent = startTrapping(0);

        const pid = spawnFrom(parent, 1, applyEntry("exit", a), {
          link: {isPriority: false},
        });

        await waitUntil(() => parent.mailbox.toArray().length > 0);

        assert.deepStrictEqual(parent.mailbox.toArray(), [exitMessage(pid, a)]);
        assert.strictEqual(parent.links.size, 0);
      });

      it("a spawned process ends with a spawner that ended before it arrived", async () => {
        const startDescribed = Scheduler.startDescribed;

        // Keeps the process waiting, so only the exit signal can end it.
        const startWaiting = (...args) => {
          const process = startDescribed(...args);
          process.next = () => Scheduler.pause((stack) => stack.pop());

          return process;
        };

        const parent = startOn(0);

        const pid = spawnFrom(
          parent,
          1,
          {type: "fun", fun: compiledFun([])},
          {link: {isPriority: false}},
        );

        end(parent, a);
        const {process} = await arrival(pid, startWaiting);

        assert.strictEqual(ProcessNumber.homeSlot(process.id), 1);
        assert.deepStrictEqual(process.exitReason, a);
      });

      it("exit/2 ends a process, kill as killed, and normal does nothing", async () => {
        const process = startOn(0);
        const [target1, target2, target3] = [1, 1, 1].map(() => startOn(1));
        target2.trapExit = true;

        exitFrom(process, target1.pid, a);
        exitFrom(process, target2.pid, killAtom);
        exitFrom(process, target3.pid, normal);
        await settleAll();

        assert.deepStrictEqual(target1.exitReason, a);
        assert.deepStrictEqual(target2.exitReason, killed);
        assert.isNull(target3.exitReason);
      });

      it("exit/2 comes after what the process has sent before", async () => {
        const process = startOn(0);
        const target = startTrapping(1);

        runIn(process, () => {
          Scheduler.send(target.pid, a);
          Erlang["exit/2"](target.pid, b);
          Scheduler.send(target.pid, c);
        });

        await settleAll();

        assert.deepStrictEqual(target.mailbox.toArray(), [
          a,
          exitMessage(process.pid, b),
          c,
        ]);
      });

      for (const [hasOption, isAhead] of [
        [true, true],
        [false, false],
      ]) {
        it(`exit/3 to an alias ${hasOption ? "goes ahead" : "goes last"} ${hasOption ? "with" : "without"} the alias's priority option, which its home knows`, async () => {
          const process = startOn(0);
          const target = startTrapping(1);

          const ref = runIn(target, () =>
            Erlang["alias/1"](
              Type.list(hasOption ? [Type.atom("priority")] : []),
            ),
          );

          Scheduler.prepareSendFor(target.pid, target, c)();

          runIn(process, () =>
            Erlang["exit/3"](ref, a, Type.list([Type.atom("priority")])),
          );

          await settleAll();

          const message = exitMessage(process.pid, a);

          assert.deepStrictEqual(
            target.mailbox.toArray(),
            isAhead ? [message, c] : [c, message],
          );
        });
      }

      it("exit/2 to an alias ends its process, and to one that is gone nothing", async () => {
        const process = startOn(0);
        const target = startOn(1);

        const [ref, goneRef] = runIn(target, () => {
          const refs = [1, 2].map(() => Erlang["alias/1"](Type.list()));
          Erlang["unalias/1"](refs[1]);
          return refs;
        });

        exitFrom(process, goneRef, a);
        await settleAll();
        assert.isNull(target.exitReason);

        exitFrom(process, ref, a);
        await settleAll();
        assert.deepStrictEqual(target.exitReason, a);
      });

      describe("by the page's root process in a handler for the adopted slot", () => {
        const originalWorkerPool = ERTS.workerPool;
        let root;

        beforeEach(() => {
          root = Scheduler.rootProcess();
          root.trapExit = true;
        });

        afterEach(() => {
          ERTS.workerPool = originalWorkerPool;
        });

        // Lets fun run as the code of the root process while an envelope for the adopted slot is handled.
        // Returns what fun returns, or throws what it throws.
        const runAsRoot = async (fun) => {
          let outcome = null;

          Threads.handlers.runAsRoot = (_body, _peerSlot, slot) => {
            assert.strictEqual(Scheduler.current(), root);
            assert.strictEqual(slot, 1);

            try {
              outcome = {result: fun()};
            } catch (error) {
              outcome = {error};
            }
          };

          Threads.post(1, {type: "runAsRoot"}, 0);
          await waitUntil(() => outcome !== null);

          if ("error" in outcome) {
            throw outcome.error;
          }

          return outcome.result;
        };

        const exitEntry = (reason) => applyEntry("exit", reason);
        const link = {isPriority: false};

        for (const slot of [null, 0, 1]) {
          const text = slot === null ? "no slot picked" : `slot ${slot} picked`;

          it(`a spawn with a link has the link before the process runs, with ${text}`, async () => {
            const pid = await runAsRoot(() =>
              spawnOn(slot, exitEntry(a), {link}),
            );

            Scheduler.run();
            await settleAll();

            assert.deepStrictEqual(root.mailbox.toArray(), [
              exitMessage(pid, a),
            ]);

            assert.strictEqual(root.links.size, 0);
          });

          it(`unlink/1 right after a spawn with a link takes it away, with ${text}`, async () => {
            await runAsRoot(() => {
              const pid = spawnOn(slot, exitEntry(a), {link});
              Erlang["unlink/1"](pid);
            });

            Scheduler.run();
            await settleAll();

            assert.deepStrictEqual(root.mailbox.toArray(), []);
            assert.strictEqual(root.links.size, 0);
          });
        }

        it("link/1 and then exit/2 give it the real reason", async () => {
          const process = startOn(1);

          await runAsRoot(() => {
            Erlang["link/1"](process.pid);
            Erlang["exit/2"](process.pid, a);
          });

          await settleAll();

          assert.deepStrictEqual(process.exitReason, a);

          assert.deepStrictEqual(root.mailbox.toArray(), [
            exitMessage(process.pid, a),
          ]);

          assert.strictEqual(root.links.size, 0);
        });

        it("link/1 to a process on an unstarted slot starts the slot first", async () => {
          let received;

          ERTS.workerPool = {
            startSlot: sinon.spy((slot) => {
              received = connectWorker(slot);
            }),
          };

          const pid = remotePid(2);

          // What a third thread has told of the process.
          const canHaveProcess = sinon
            .stub(Threads, "canHaveProcess")
            .returns(true);

          await runAsRoot(() => Erlang["link/1"](pid));
          canHaveProcess.restore();

          sinon.assert.calledOnceWithExactly(ERTS.workerPool.startSlot, 2);

          assert.deepStrictEqual(await bodiesSoFar(received, 2), [
            {
              type: "link",
              number: ProcessNumber.encode(2, 2, 3),
              from: root.id,
            },
          ]);
        });
      });
    });

    describe("from a worker, with the page's own processes", () => {
      let receivedByPage;

      beforeEach(() => {
        becomeWorker(1);
        receivedByPage = connectWorker(0, 1);
      });

      it("link/1 to PIDs 0 to 2 reaches the page, and so does the end", async () => {
        const process = startOn(1);

        runIn(process, () => {
          for (const number of [0, 1, 2]) {
            Erlang["link/1"](Scheduler.pidFor(number));
          }
        });

        kill(process);

        const all = (await receive(receivedByPage, 6)).map(({body}) => body);

        assert.deepStrictEqual(
          all.map(({number, type}) => [type, number]),
          [
            ["link", 0],
            ["link", 1],
            ["link", 2],
            ["linkExit", 0],
            ["linkExit", 1],
            ["linkExit", 2],
          ],
        );
      });

      it("exit/2 to PID 0 reaches the page, and not the worker's root process", async () => {
        const process = startOn(1);
        exitFrom(process, ERTS.INIT_PID, a);

        const [{body}] = await receive(receivedByPage, 1);
        assert.strictEqual(body.type, "exit");
        assert.strictEqual(body.number, 0);
      });

      it("a link to the worker's root process leaves the one to the page's alone", async () => {
        const root = Scheduler.current();
        const process = startOn(1);

        // As the root, which runs the code outside any process.
        Erlang["link/1"](process.pid);
        linkFrom(process, ERTS.INIT_PID);

        assert.deepStrictEqual(linksOf(process), [root.pid, ERTS.INIT_PID]);

        const consoleError = sinon.stub(console, "error");
        end(process, a);

        assert.deepStrictEqual(
          (await bodiesSoFar(receivedByPage, 0, 1)).map(({number, type}) => [
            type,
            number,
          ]),
          [
            ["link", 0],
            ["linkExit", 0],
          ],
        );

        assert.strictEqual(root.links.size, 0);
        sinon.assert.calledOnce(consoleError);
      });

      it("an unlink of the page's root process leaves the link to the worker's alone", async () => {
        const root = Scheduler.current();
        const process = startOn(1);

        linkFrom(process, ERTS.INIT_PID);
        Erlang["link/1"](process.pid);
        unlinkFrom(process, ERTS.INIT_PID);

        assert.deepStrictEqual(linksOf(process), [root.pid]);
        assert.deepStrictEqual(linksOf(root), [process.pid]);

        unlinkFrom(process, root.pid);

        assert.deepStrictEqual(linksOf(process), []);
        assert.strictEqual(root.links.size, 0);

        assert.deepStrictEqual(
          (await bodiesSoFar(receivedByPage, 0, 1)).map(({number, type}) => [
            type,
            number,
          ]),
          [
            ["link", 0],
            ["unlink", 0],
          ],
        );
      });

      it("the worker's root process logs and ignores an exit signal from the page", async () => {
        const root = Scheduler.current();
        const consoleError = sinon.stub(console, "error");
        const from = ProcessNumber.encode(0, 0, 3);

        postFrom(0, {type: "link", number: root.id, from: from});

        postFrom(0, {
          type: "linkExit",
          number: root.id,
          from: from,
          reason: Serializer.serialize(a, "client"),
        });

        await settleFrom(0);

        sinon.assert.calledOnce(consoleError);
        assert.isNull(root.exitReason);
        assert.strictEqual(root.links.size, 0);
      });
    });

    it("a process on the page can be linked to its own root process and a worker's", async () => {
      const received = connectWorker(1);
      const pageRoot = Scheduler.current();
      const process = startOn(0);

      linkFrom(process, pageRoot.pid);
      linkFrom(process, rootPidOf(1));

      assert.deepStrictEqual(linksOf(process), [pageRoot.pid, rootPidOf(1)]);

      unlinkFrom(process, pageRoot.pid);

      assert.deepStrictEqual(linksOf(process), [rootPidOf(1)]);
      assert.strictEqual(pageRoot.links.size, 0);

      kill(process);

      assert.deepStrictEqual(
        (await bodiesSoFar(received)).map(({number, type}) => [type, number]),
        [
          ["link", ProcessNumber.ofRoot(1)],
          ["linkExit", ProcessNumber.ofRoot(1)],
        ],
      );
    });

    it("the page's devices can be linked from a worker, and stay when it ends", async () => {
      const received = connectWorker(1);
      const from = ProcessNumber.encode(1, 1, 3);

      postFrom(1, {type: "link", number: 1, from: from});
      await settleFrom(1);

      const device = Scheduler.lookup(StandardDevices.userPid);
      assert.strictEqual(device.links.size, 1);

      postFrom(1, {
        type: "linkExit",
        number: 1,
        from: from,
        reason: Serializer.serialize(killAtom, "client"),
      });

      await settleFrom(1);

      assert.strictEqual(device.links.size, 0);
      assert.isNull(device.exitReason);
      assert.lengthOf(await bodiesSoFar(received), 0);
    });
  });

  describe("monitors", () => {
    const noproc = Type.atom("noproc");
    const processType = Type.atom("process");

    const monitorFrom = (process, item, ...options) =>
      runIn(process, () =>
        options.length === 0
          ? Erlang["monitor/2"](processType, item)
          : Erlang["monitor/3"](processType, item, Type.list(options)),
      );

    const option = (name, value) => Type.tuple([Type.atom(name), value]);

    const demonitorFrom = (process, ref, ...options) =>
      runIn(process, () =>
        Erlang["demonitor/2"](ref, Type.list(options.map(Type.atom))),
      );

    const end = (process, reason) =>
      runIn(process, () => Erlang["exit/1"](reason));

    const downMessage = (ref, item, reason, tag = Type.atom("DOWN")) =>
      Type.tuple([tag, ref, processType, item, reason]);

    const messagesOf = (process) => process.mailbox.toArray();

    describe("with a process of a worker", () => {
      let process, received, remote, remoteNumber;

      beforeEach(() => {
        received = connectWorker(1);
        process = startOn(0);
        remote = remotePid(1);
        remoteNumber = ProcessNumber.encode(1, 1, 3);
      });

      const fromRemote = async (type, fields = {}) => {
        postFrom(1, {
          type: type,
          number: process.id,
          from: remoteNumber,
          ...fields,
        });

        await settleFrom(1);
      };

      const downFrom = (ref, reason) =>
        fromRemote("down", {
          key: Type.encodeMapKey(ref),
          reason: Serializer.serialize(reason, "client"),
        });

      const reasonOf = ({reason}) => Deserializer.deserialize(reason);

      it("monitor/2 tells the slot of the process, and keeps the entry here", async () => {
        const ref = monitorFrom(process, remote);
        const key = Type.encodeMapKey(ref);

        assert.deepStrictEqual(
          [...process.monitors],
          [
            [
              key,
              {
                ref: ref,
                owner: process,
                target: null,
                remoteNumber: remoteNumber,
                type: processType,
                item: remote,
                key: key,
                tag: null,
                priority: false,
              },
            ],
          ],
        );

        assert.deepStrictEqual(await bodiesSoFar(received), [
          {type: "monitor", number: remoteNumber, from: process.id, key: key},
        ]);

        assert.deepStrictEqual(messagesOf(process), []);
      });

      it("monitor/2 gives noproc at once for a PID that no process can have", async () => {
        const pid = remotePid(9);
        const ref = monitorFrom(process, pid);

        assert.deepStrictEqual(messagesOf(process), [
          downMessage(ref, pid, noproc),
        ]);

        assert.lengthOf(await bodiesSoFar(received), 0);
      });

      it("a DOWN gives its message with the reason once, and takes the monitor away", async () => {
        const ref = monitorFrom(process, remote);
        await downFrom(ref, a);
        await downFrom(ref, b);

        assert.deepStrictEqual(messagesOf(process), [
          downMessage(ref, remote, a),
        ]);

        assert.strictEqual(process.monitors.size, 0);
      });

      it("a DOWN wakes a process that waits for a message", async () => {
        const waiting = actingFor(0, () =>
          Scheduler.spawn(
            () => Scheduler.waitForMessage((stack) => stack.pop()),
            [],
          ),
        );

        Scheduler.run();
        assert.strictEqual(waiting.status, "waiting");

        const ref = ERTS.uniqueReference();
        Scheduler.monitorPid(waiting, remote, ref, processType, remote);

        postFrom(1, {
          type: "down",
          number: waiting.id,
          from: remoteNumber,
          key: Type.encodeMapKey(ref),
          reason: Serializer.serialize(a, "client"),
        });

        await waitUntil(() => waiting.status === "done");
      });

      it("a DOWN has the monitor's tag and goes ahead with the priority option", async () => {
        const ref = monitorFrom(
          process,
          remote,
          option("tag", c),
          Type.atom("priority"),
        );

        Scheduler.send(process.pid, b);
        await downFrom(ref, a);

        assert.deepStrictEqual(messagesOf(process), [
          downMessage(ref, remote, a, c),
          b,
        ]);
      });

      it("a DOWN to a process that has ended is dropped", async () => {
        const ref = monitorFrom(process, remote);
        kill(process);
        await downFrom(ref, a);

        assert.isNull(process.mailbox);
      });

      it("a DOWN whose reason can't be read has the error's text", async () => {
        const ref = monitorFrom(process, remote);

        await fromRemote("down", {
          key: Type.encodeMapKey(ref),
          reason: "not a term",
        });

        const [message] = messagesOf(process);
        assert.isTrue(Type.isBinary(Type.tupleGet(message, 4)));
      });

      it("demonitor/2 takes the monitor away at once and tells the other slot", async () => {
        const ref = monitorFrom(process, remote);
        const key = Type.encodeMapKey(ref);

        assert.deepStrictEqual(
          demonitorFrom(process, ref, "flush", "info"),
          Type.boolean(true),
        );

        assert.strictEqual(process.monitors.size, 0);

        // Its DOWN was on its way.
        await downFrom(ref, a);
        assert.deepStrictEqual(messagesOf(process), []);

        assert.deepStrictEqual((await bodiesSoFar(received)).slice(1), [
          {type: "demonitor", number: remoteNumber, from: process.id, key: key},
        ]);
      });

      it("demonitor/2 flushes a DOWN that has arrived, with nothing sent", async () => {
        const ref = monitorFrom(process, remote);
        await downFrom(ref, a);

        assert.deepStrictEqual(
          demonitorFrom(process, ref, "flush", "info"),
          Type.boolean(false),
        );

        assert.deepStrictEqual(messagesOf(process), []);
        assert.deepStrictEqual(bodyTypes(await receive(received, 1)), [
          "monitor",
        ]);
      });

      it("the owner's end takes the monitor away, after what it has sent", async () => {
        const ref = monitorFrom(process, remote);

        runIn(process, () => {
          Scheduler.send(remote, a);
          Erlang["exit/1"](b);
        });

        const all = await bodiesSoFar(received);

        assert.deepStrictEqual(
          all.map(({type}) => type),
          ["monitor", "message", "demonitor"],
        );

        assert.deepStrictEqual(all[2], {
          type: "demonitor",
          number: remoteNumber,
          from: process.id,
          key: Type.encodeMapKey(ref),
        });
      });

      it("the end of the process sends a DOWN after the messages and the exit signal", async () => {
        await fromRemote("monitor", {key: "my_key"});
        await fromRemote("link");

        runIn(process, () => {
          Scheduler.send(remote, a);
          Erlang["exit/1"](b);
        });

        const all = await bodiesSoFar(received);

        assert.deepStrictEqual(
          all.map(({type}) => type),
          ["message", "linkExit", "down"],
        );

        assert.strictEqual(all[2].number, remoteNumber);
        assert.strictEqual(all[2].from, process.id);
        assert.strictEqual(all[2].key, "my_key");
        assert.deepStrictEqual(reasonOf(all[2]), b);
      });

      it("the end sends its DOWN messages before it takes its own monitors away", async () => {
        monitorFrom(process, remote);
        await fromRemote("monitor", {key: "my_key"});
        kill(process);

        assert.deepStrictEqual(
          (await bodiesSoFar(received)).map(({type}) => type),
          ["monitor", "down", "demonitor"],
        );
      });

      it("the DOWN has the inspected text of a reason that can't be written", async () => {
        sinon.stub(Interpreter, "inspect").returns("my text");
        await fromRemote("monitor", {key: "my_key"});
        end(process, unwritableFun());

        const [body] = await bodiesSoFar(received);
        assert.deepStrictEqual(reasonOf(body), Type.bitstring("my text"));
      });

      it("monitors of both slots fire oldest first", async () => {
        const order = [];
        const watching = startOn(0);

        sinon
          .stub(RemoteProcesses, "sendDown")
          .callsFake(({key}) => order.push([key, messagesOf(watching).length]));

        await fromRemote("monitor", {key: "my_key_1"});
        monitorFrom(watching, process.pid);
        await fromRemote("monitor", {key: "my_key_2"});
        kill(process);

        assert.deepStrictEqual(order, [
          ["my_key_1", 0],
          ["my_key_2", 1],
        ]);
      });

      it("the end sends no DOWN for a monitor that the other side took away", async () => {
        await fromRemote("monitor", {key: "my_key_1"});
        await fromRemote("monitor", {key: "my_key_2"});
        await fromRemote("demonitor", {key: "my_key_1"});
        kill(process);

        assert.deepStrictEqual(
          (await bodiesSoFar(received)).map(({key}) => key),
          ["my_key_2"],
        );
      });

      it("a monitor on a process that has ended is answered with noproc", async () => {
        kill(process);
        await fromRemote("monitor", {key: "my_key"});

        const [body] = await bodiesSoFar(received);

        assert.strictEqual(body.type, "down");
        assert.strictEqual(body.number, remoteNumber);
        assert.strictEqual(body.from, process.id);
        assert.strictEqual(body.key, "my_key");
        assert.deepStrictEqual(reasonOf(body), noproc);
      });

      it("a demonitor for a process that has ended or has no monitor does nothing", async () => {
        await fromRemote("demonitor", {key: "my_key"});
        kill(process);
        await fromRemote("demonitor", {key: "my_key"});

        assert.lengthOf(await bodiesSoFar(received), 0);
      });

      for (const [mode, isKept] of [
        ["explicit_unalias", true],
        ["demonitor", false],
        ["reply_demonitor", false],
      ]) {
        it(`a DOWN ${isKept ? "keeps" : "drops"} the alias with ${mode}`, async () => {
          const ref = monitorFrom(
            process,
            remote,
            option("alias", Type.atom(mode)),
          );

          assert.isNotNull(Scheduler.lookupAlias(ref));
          await downFrom(ref, a);
          assert.strictEqual(Scheduler.lookupAlias(ref) !== null, isKept);
        });
      }

      it("a message through a reply_demonitor alias takes the monitor away on both slots", async () => {
        const ref = monitorFrom(
          process,
          remote,
          option("alias", Type.atom("reply_demonitor")),
        );

        await fromRemote("aliasMessage", {
          ref: Serializer.serialize(ref, "client"),
          message: Serializer.serialize(a, "client"),
          isPriority: false,
        });

        await downFrom(ref, b);

        assert.deepStrictEqual(messagesOf(process), [a]);
        assert.isNull(Scheduler.lookupAlias(ref));

        assert.deepStrictEqual(
          (await bodiesSoFar(received)).map(({type}) => type),
          ["monitor", "demonitor"],
        );
      });

      it("the spawn has the monitor's key, and the spawner the entry and the alias", async () => {
        const ref = ERTS.uniqueReference();

        const pid = spawnFrom(process, 1, entry, {
          monitor: {
            ref: ref,
            options: {tag: b, alias: "demonitor", priority: true},
          },
        });

        const [{body}] = await receive(received, 1);
        assert.strictEqual(body.monitorKey, Type.encodeMapKey(ref));
        assert.strictEqual(body.parentNumber, process.id);

        const [monitor] = process.monitors.values();
        assert.deepStrictEqual(monitor.item, pid);
        assert.strictEqual(monitor.remoteNumber, body.number);
        assert.deepStrictEqual(monitor.tag, b);
        assert.isTrue(monitor.priority);
        assert.strictEqual(Scheduler.lookupAlias(ref).mode, "demonitor");
      });

      it("the spawn has no monitor's key without the monitor option", async () => {
        spawnFrom(process, 1, entry);

        const [{body}] = await receive(received, 1);
        assert.isNull(body.monitorKey);
        assert.isNull(process.monitors);
      });

      it("raises for a monitor of a process that has ended, with nothing sent", async () => {
        kill(process);
        const message = "can't monitor from or on a process that has ended";
        const ref = ERTS.uniqueReference();

        assert.throws(
          () => Scheduler.monitorPid(process, remote, ref, processType, remote),
          message,
        );

        sinon.stub(Scheduler, "current").returns(process);

        assert.throws(
          () => spawnOn(1, entry, {monitor: {ref: ref, options: {}}}),
          message,
        );

        assert.lengthOf(await bodiesSoFar(received), 0);
      });

      it("a reset drops the monitors from and on other slots, and no others", async () => {
        const other = startOn(0);
        monitorFrom(process, remote);
        monitorFrom(process, other.pid);
        monitorFrom(other, process.pid);
        await fromRemote("monitor", {key: "my_key"});
        assert.strictEqual(process.monitoredBy.size, 2);

        Scheduler.reset();

        assert.strictEqual(process.monitors.size, 1);
        assert.strictEqual(process.monitoredBy.size, 1);
      });
    });

    describe("with a process of an adopted slot", () => {
      beforeEach(() => adoptSlot(1));

      const settleAll = async () => {
        for (let i = 0; i < 3; ++i) {
          await settle(0, 1);
          await settle(1, 0);
        }
      };

      it("the DOWN comes after a message sent before the end, and after the EXIT", async () => {
        const process = startOn(0);
        const ending = startOn(1);
        process.trapExit = true;

        const ref = monitorFrom(process, ending.pid);
        runIn(process, () => Erlang["link/1"](ending.pid));
        await settleAll();

        runIn(ending, () => {
          Scheduler.send(process.pid, a);
          Erlang["exit/1"](b);
        });

        // Nothing goes past the channel.
        assert.deepStrictEqual(messagesOf(process), []);

        await settleAll();

        assert.deepStrictEqual(messagesOf(process), [
          a,
          Type.tuple([Type.atom("EXIT"), ending.pid, b]),
          downMessage(ref, ending.pid, b),
        ]);
      });

      it("the DOWN comes after the ETS-TRANSFER of the ended process", async () => {
        const heir = startOn(0);
        let table;

        const owner = startOn(1, () => {
          table = createTable({pid: heir.pid, data: c});
        });

        const ref = monitorFrom(heir, owner.pid);
        await settleAll();
        end(owner, a);
        await settleAll();

        assert.deepStrictEqual(messagesOf(heir), [
          Type.tuple([Type.atom("ETS-TRANSFER"), table.id, owner.pid, c]),
          downMessage(ref, owner.pid, a),
        ]);
      });

      it("monitor/2 by name goes over the channel too, and the DOWN has the name", async () => {
        const name = Type.atom("my_name");
        const process = startOn(0);
        const target = startOn(1);
        Scheduler.register(name, target);

        const ref = monitorFrom(process, name);
        assert.isNull(target.monitoredBy);
        await settleAll();
        assert.strictEqual(target.monitoredBy.size, 1);

        end(target, a);
        await settleAll();

        const item = Type.tuple([name, Type.atom(ERTS.nodeTable.CLIENT_NODE)]);

        assert.deepStrictEqual(messagesOf(process), [
          downMessage(ref, item, a),
        ]);
      });

      it("monitor/2 of a process that has ended gives noproc", async () => {
        const process = startOn(0);
        const ended = startOn(1);
        kill(ended);

        const ref = monitorFrom(process, ended.pid);
        await settleAll();

        assert.deepStrictEqual(messagesOf(process), [
          downMessage(ref, ended.pid, noproc),
        ]);

        assert.strictEqual(process.monitors.size, 0);
      });

      it("demonitor/2 with flush drops a DOWN that is on its way", async () => {
        const process = startOn(0);
        const ending = startOn(1);
        const ref = monitorFrom(process, ending.pid);
        await settleAll();

        end(ending, a);

        assert.deepStrictEqual(
          demonitorFrom(process, ref, "flush", "info"),
          Type.boolean(true),
        );

        await settleAll();
        assert.deepStrictEqual(messagesOf(process), []);
      });

      it("demonitor/2 and the owner's end take the monitor away on the other slot", async () => {
        const process = startOn(0);
        const target = startOn(1);
        const ref = monitorFrom(process, target.pid);
        monitorFrom(process, target.pid);
        await settleAll();
        assert.strictEqual(target.monitoredBy.size, 2);

        demonitorFrom(process, ref);
        await settleAll();
        assert.strictEqual(target.monitoredBy.size, 1);

        kill(process);
        await settleAll();
        assert.strictEqual(target.monitoredBy.size, 0);
      });

      it("a spawned process that ends at once sends its DOWN to the spawner", async () => {
        const parent = startOn(0);
        const ref = ERTS.uniqueReference();

        const pid = spawnFrom(parent, 1, applyEntry("exit", a), {
          monitor: {ref: ref, options: {}},
        });

        await waitUntil(() => messagesOf(parent).length > 0);

        assert.deepStrictEqual(messagesOf(parent), [downMessage(ref, pid, a)]);

        assert.strictEqual(parent.monitors.size, 0);
      });

      it("a process spawned with a link and a monitor gives the EXIT, then the DOWN", async () => {
        const parent = startOn(0);
        parent.trapExit = true;
        const ref = ERTS.uniqueReference();

        const pid = spawnFrom(parent, 1, applyEntry("exit", a), {
          link: {isPriority: false},
          monitor: {ref: ref, options: {}},
        });

        await waitUntil(() => messagesOf(parent).length > 1);

        assert.deepStrictEqual(messagesOf(parent), [
          Type.tuple([Type.atom("EXIT"), pid, a]),
          downMessage(ref, pid, a),
        ]);
      });

      it("the root process can have a monitor, and be watched from the other slot", async () => {
        const root = Scheduler.current();
        const process = startOn(1);

        const ref = Erlang["monitor/2"](processType, process.pid);
        monitorFrom(process, root.pid);
        await settleAll();

        assert.strictEqual(root.monitoredBy.size, 1);
        assert.deepStrictEqual(messagesOf(process), []);

        end(process, a);
        await settleAll();

        assert.strictEqual(root.monitoredBy.size, 0);

        assert.deepStrictEqual(messagesOf(root), [
          downMessage(ref, process.pid, a),
        ]);
      });

      it("a process of the adopted slot can watch one of the page's own", async () => {
        const process = startOn(1);
        const target = startOn(0);

        const ref = monitorFrom(process, target.pid);
        await settleAll();
        end(target, a);
        await settleAll();

        assert.deepStrictEqual(messagesOf(process), [
          downMessage(ref, target.pid, a),
        ]);
      });

      it("spawn_opt/4 with the monitor option, as in spawn_monitor, watches a process that it starts there", async () => {
        const parent = startOn(0);

        const result = runIn(parent, () => {
          Threads.nextSpawnSlot = 1;

          return Erlang["spawn_opt/4"](
            erlang,
            Type.atom("exit"),
            Type.list([a]),
            Type.list([Type.atom("monitor")]),
          );
        });

        const [pid, ref] = Type.tupleToArray(result);

        assert.deepStrictEqual(
          pid,
          Scheduler.pidFor(ProcessNumber.encode(0, 1, 3)),
        );

        await waitUntil(() => messagesOf(parent).length > 0);

        assert.deepStrictEqual(messagesOf(parent), [downMessage(ref, pid, a)]);
      });

      it("spawn_request/4 with the monitor option gives the reply, then the DOWN with the same reference", async () => {
        const parent = startOn(0);

        const ref = runIn(parent, () => {
          Threads.nextSpawnSlot = 1;

          return Erlang_Erts_Internal["spawn_request/4"](
            erlang,
            Type.atom("exit"),
            Type.list([a]),
            Type.list([Type.atom("monitor")]),
          );
        });

        const pid = Scheduler.pidFor(ProcessNumber.encode(0, 1, 3));

        await waitUntil(() => messagesOf(parent).length > 1);

        assert.deepStrictEqual(messagesOf(parent), [
          Type.tuple([Type.atom("spawn_reply"), ref, Type.atom("ok"), pid]),
          downMessage(ref, pid, a),
        ]);
      });
    });

    it("a monitor from a third slot waits for the spawn of its target", async () => {
      const received = connectWorker(2);
      connectWorker(1);

      const number = ProcessNumber.encode(1, 0, 3);
      const key = Type.encodeMapKey(referenceOf(2));
      const from = ProcessNumber.encode(2, 2, 3);

      postFrom(2, {type: "monitor", number: number, from: from, key: key}, [
        [ProcessNumber.slotPair(1, 0), 1],
      ]);

      for (let i = 0; i < 10; ++i) {
        await waitForEventLoop();
      }

      // No noproc.
      assert.deepStrictEqual(await bodiesSoFar(received, 2), []);

      postFrom(1, {
        type: "spawn",
        number: number,
        entryType: "apply",
        entry: Serializer.serialize(
          Type.tuple([erlang, Type.atom("exit"), Type.list([a])]),
          "client",
        ),
        flags: null,
        groupLeader: Serializer.serialize(StandardDevices.userPid, "client"),
        origin: null,
        parentNumber: ProcessNumber.encode(1, 1, 3),
        isLinked: false,
        monitorKey: null,
      });

      await receive(received, 1);

      assert.deepStrictEqual(await bodiesSoFar(received, 2), [
        {
          type: "down",
          number: from,
          from: number,
          key: key,
          reason: Serializer.serialize(a, "client"),
        },
      ]);
    });

    // What io:request/2 does, whose code waits for the reply or the DOWN.
    describe("an :io request from a worker", () => {
      const ioRequest = (from, ref) =>
        Type.tuple([
          Type.atom("io_request"),
          from,
          ref,
          Type.tuple([
            Type.atom("put_chars"),
            Type.atom("unicode"),
            Type.bitstring("my_text"),
          ]),
        ]);

      const namedItem = (name) =>
        Type.tuple([Type.atom(name), Type.atom(ERTS.nodeTable.CLIENT_NODE)]);

      for (const [text, number, getItem, expectedItem] of [
        ["by PID", 1, () => StandardDevices.userPid, null],
        ["as user", 1, () => Type.atom("user"), () => namedItem("user")],
        [
          "as standard_error",
          2,
          () => Type.atom("standard_error"),
          () => namedItem("standard_error"),
        ],
      ]) {
        it(`monitors the page's device ${text}, from the worker's side`, async () => {
          becomeWorker(1);
          const received = connectWorker(0, 1);
          const process = startOn(1);

          const ref = runIn(process, () => {
            const ref = Erlang["monitor/2"](processType, getItem());
            const device = Scheduler.pidFor(number);
            Scheduler.send(device, ioRequest(process.pid, ref));

            return ref;
          });

          // No noproc.
          assert.deepStrictEqual(messagesOf(process), []);

          assert.deepStrictEqual(
            [...process.monitors.values()][0].item,
            expectedItem === null ? getItem() : expectedItem(),
          );

          demonitorFrom(process, ref, "flush");

          assert.deepStrictEqual(
            (await bodiesSoFar(received, 0, 1)).map((body) => [
              body.type,
              body.number,
            ]),
            [
              ["monitor", number],
              ["message", number],
              ["demonitor", number],
            ],
          );
        });
      }

      it("gets its reply and no DOWN, from the page's side", async () => {
        const printed = [];

        StandardDevices.reset();
        StandardDevices.terminal = {write: (text) => printed.push(text)};

        try {
          const received = connectWorker(1);
          const from = ProcessNumber.encode(1, 1, 3);
          const ref = referenceOf(1);
          const key = Type.encodeMapKey(ref);

          postFrom(1, {type: "monitor", number: 1, from: from, key: key});

          postFrom(1, {
            type: "message",
            number: 1,
            message: Serializer.serialize(
              ioRequest(remotePid(1), ref),
              "client",
            ),
            isPriority: false,
          });

          await settleFrom(1);

          const device = Scheduler.lookup(StandardDevices.userPid);
          assert.strictEqual(device.monitoredBy.size, 1);

          postFrom(1, {type: "demonitor", number: 1, from: from, key: key});
          await settleFrom(1);

          assert.strictEqual(device.monitoredBy.size, 0);
          assert.deepStrictEqual(printed, ["my_text"]);

          const all = await bodiesSoFar(received);

          assert.deepStrictEqual(
            all.map(({type}) => type),
            ["message"],
          );

          assert.deepStrictEqual(
            Deserializer.deserialize(all[0].message),
            Type.tuple([Type.atom("io_reply"), ref, Type.atom("ok")]),
          );
        } finally {
          StandardDevices.reset();
        }
      });
    });
  });

  // OTP's compiled erlang:group_leader/2 isn't here, so the processes of these tests do what it does.
  describe("erts_internal:group_leader/2,3", () => {
    const badarg = Type.atom("badarg");
    const falseTerm = Type.boolean(false);
    const ok = Type.atom("ok");
    const trueTerm = Type.boolean(true);

    const groupLeader2 = Erlang_Erts_Internal["group_leader/2"];
    const groupLeader3 = Erlang_Erts_Internal["group_leader/3"];

    const leader = Type.pid("a@host", [6, 0, 7]);

    // Starts a process on the slot that sets the group leader of the process with the PID and then waits for
    // messages. Returns it with the reference of its request.
    const startSetting = (slot, pid, newLeader = leader) => {
      let ref;

      const process = startOn(slot, () => {
        ref = ERTS.uniqueReference();

        assert.deepStrictEqual(groupLeader2(newLeader, pid), falseTerm);
        assert.deepStrictEqual(groupLeader3(newLeader, pid, ref), ok);
      });

      assert.strictEqual(process.status, "waiting");

      return {process, ref};
    };

    // Waits for the message with the result.
    const assertResult = async ({process, ref}, result) => {
      await waitUntil(() => process.mailbox.length > 0);

      assert.deepStrictEqual(process.mailbox.toArray(), [
        Type.tuple([ref, result]),
      ]);
    };

    const requestBody = (from, ref, pid, newLeader = leader) => ({
      type: "request",
      from: from,
      op: "groupLeader",
      ref: Serializer.serialize(ref, "client"),
      args: [pid, newLeader].map((term) =>
        Serializer.serialize(term, "client"),
      ),
    });

    it("sets it at once for a process of the slot's own", () => {
      adoptSlot(1);

      for (const slot of [0, 1]) {
        const target = startOn(slot);

        const process = startOn(slot, () => {
          assert.deepStrictEqual(groupLeader2(leader, target.pid), trueTerm);
        });

        assert.deepStrictEqual(process.mailbox.toArray(), []);
        assert.strictEqual(target.groupLeader, leader);
      }
    });

    for (const [slot, targetSlot] of [
      [0, 1],
      [1, 0],
    ]) {
      it(`has slot ${targetSlot} set it for slot ${slot}, both of this thread`, async () => {
        adoptSlot(1);

        const target = startOn(targetSlot);
        const groupLeaderBefore = target.groupLeader;
        const setting = startSetting(slot, target.pid);

        assert.strictEqual(target.groupLeader, groupLeaderBefore);

        await assertResult(setting, trueTerm);
        assert.deepStrictEqual(target.groupLeader, leader);
      });
    }

    it("gives badarg for a process of another slot that has ended", async () => {
      adoptSlot(1);

      const target = startOn(1);
      kill(target);

      await assertResult(startSetting(0, target.pid), badarg);
    });

    it("gives badarg for a process that ends by a signal sent before", async () => {
      adoptSlot(1);

      const target = startOn(1);

      const {process, ref} = startSetting(0, target.pid);
      await assertResult({process, ref}, trueTerm);

      let secondRef;

      const second = startOn(0, () => {
        secondRef = ERTS.uniqueReference();
        Erlang["exit/2"](target.pid, Type.atom("kill"));
        groupLeader3(leader, target.pid, secondRef);
      });

      await assertResult({process: second, ref: secondRef}, badarg);
    });

    it("gives badarg for a made-up PID of another slot", async () => {
      adoptSlot(1);

      await assertResult(startSetting(0, remotePid(1, 999)), badarg);
    });

    it("gives badarg for a made-up PID of a slot that can't have a process, and posts nothing", () => {
      const post = sinon.spy(Threads, "post");
      const pid = remotePid(5);
      const ref = ERTS.uniqueReference();

      const process = startOn(0, () => {
        assert.deepStrictEqual(groupLeader2(leader, pid), badarg);
        assert.deepStrictEqual(groupLeader3(leader, pid, ref), ok);
      });

      assert.deepStrictEqual(process.mailbox.toArray(), [
        Type.tuple([ref, badarg]),
      ]);

      sinon.assert.notCalled(post);
    });

    it("posts the request to a worker and gets its message", async () => {
      const received = connectWorker(1);
      const pid = remotePid(1);
      const setting = startSetting(0, pid);

      assert.deepStrictEqual(await bodiesSoFar(received), [
        requestBody(setting.process.id, setting.ref, pid),
      ]);

      postFrom(1, {
        type: "message",
        number: setting.process.id,
        message: Serializer.serialize(
          Type.tuple([setting.ref, trueTerm]),
          "client",
        ),
        isPriority: false,
      });

      await assertResult(setting, trueTerm);
    });

    it("does what a worker requests and sends it the message", async () => {
      const received = connectWorker(1);
      const from = ProcessNumber.encode(1, 1, 3);
      const ref = referenceOf(1);
      const target = startOn(0);

      postFrom(1, requestBody(from, ref, target.pid));
      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(target.groupLeader, leader);

      assert.deepStrictEqual(body, {
        type: "message",
        number: from,
        message: Serializer.serialize(Type.tuple([ref, trueTerm]), "client"),
        isPriority: false,
      });
    });

    it("works for the page's root process and its devices", async () => {
      const received = connectWorker(1);
      const from = ProcessNumber.encode(1, 1, 3);

      for (const number of [0, 1, 2]) {
        postFrom(
          1,
          requestBody(from, referenceOf(1), Scheduler.pidFor(number)),
        );
      }

      const envelopes = await receive(received, 3);

      assert.deepStrictEqual(
        envelopes.map(
          ({body}) =>
            Type.tupleToArray(Deserializer.deserialize(body.message))[1],
        ),
        [trueTerm, trueTerm, trueTerm],
      );

      for (const number of [0, 1, 2]) {
        assert.deepStrictEqual(
          Scheduler.lookup(Scheduler.pidFor(number)).groupLeader,
          leader,
        );
      }
    });

    it("goes to the page for its root process from a worker", async () => {
      becomeWorker(1);

      const received = connectWorker(0, 1);
      const {process, ref} = startSetting(1, ERTS.INIT_PID);

      assert.deepStrictEqual(await bodiesSoFar(received, 0, 1), [
        requestBody(process.id, ref, ERTS.INIT_PID),
      ]);
    });

    it("sends badarg, and throws the error on, when the group leader can't be read", async () => {
      const received = connectWorker(1);
      const from = ProcessNumber.encode(1, 1, 3);
      const ref = referenceOf(1);
      const target = startOn(0);
      const groupLeaderBefore = target.groupLeader;

      // The serializer's delimiter is in the name of the node.
      const unreadable = Type.pid("a\x7Fb@host", [1, 2, 3]);

      assert.throws(() =>
        RemoteProcesses.handleRequest(
          requestBody(from, ref, target.pid, unreadable),
          1,
          0,
        ),
      );

      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(
        Deserializer.deserialize(body.message),
        Type.tuple([ref, badarg]),
      );

      assert.strictEqual(target.groupLeader, groupLeaderBefore);
    });

    it("raises in code that can't wait, with nothing posted, for a process of another slot only", () => {
      adoptSlot(1);

      const own = startOn(0);
      const other = startOn(1);
      const groupLeaderBefore = other.groupLeader;
      const post = sinon.spy(Threads, "post");

      assert.deepStrictEqual(groupLeader2(leader, own.pid), trueTerm);
      assert.deepStrictEqual(groupLeader2(leader, other.pid), falseTerm);

      assert.throws(
        () => groupLeader3(leader, other.pid, ERTS.uniqueReference()),
        /wait for a message/,
      );

      sinon.assert.notCalled(post);
      assert.strictEqual(other.groupLeader, groupLeaderBefore);
    });
  });

  // OTP's compiled erlang:process_flag/3 isn't here, so the processes of these tests do what it does.
  describe("erts_internal:process_flag/3", () => {
    const badarg = Type.atom("badarg");
    const badtype = Type.atom("badtype");
    const saveCalls = Type.atom("save_calls");

    const processFlag = Erlang_Erts_Internal["process_flag/3"];

    // Starts a process on the slot that sets the flag of the process with the PID and then waits for messages.
    // Returns it with what the port returned.
    const startSetting = (slot, pid, value, flag = saveCalls) => {
      let result;

      const process = startOn(slot, () => {
        result = processFlag(pid, flag, value);
      });

      assert.strictEqual(process.status, "waiting");

      return {process, result};
    };

    // Waits for the message with the result, which has the reference that the port returned.
    const assertResult = async ({process, result: ref}, result) => {
      assert.isTrue(Type.isReference(ref));

      await waitUntil(() => process.mailbox.length > 0);

      assert.deepStrictEqual(process.mailbox.toArray(), [
        Type.tuple([ref, result]),
      ]);
    };

    const requestBody = (from, ref, pid, value) => ({
      type: "request",
      from: from,
      op: "processFlag",
      ref: Serializer.serialize(ref, "client"),
      args: [pid, saveCalls, value].map((term) =>
        Serializer.serialize(term, "client"),
      ),
    });

    it("sets it at once for a process of the slot's own", () => {
      adoptSlot(1);

      for (const slot of [0, 1]) {
        const target = startOn(slot);

        const {process, result} = startSetting(
          slot,
          target.pid,
          Type.integer(5),
        );

        assert.deepStrictEqual(result, Type.integer(0));
        assert.deepStrictEqual(process.mailbox.toArray(), []);
        assert.deepStrictEqual(target.flags.get("save_calls"), Type.integer(5));
      }
    });

    for (const [slot, targetSlot] of [
      [0, 1],
      [1, 0],
    ]) {
      it(`has slot ${targetSlot} set it for slot ${slot}, both of this thread`, async () => {
        adoptSlot(1);

        const target = startOn(targetSlot);
        const first = startSetting(slot, target.pid, Type.integer(5));

        assert.isUndefined(target.flags?.get("save_calls"));

        await assertResult(first, Type.integer(0));
        assert.deepStrictEqual(target.flags.get("save_calls"), Type.integer(5));

        const second = startSetting(slot, target.pid, Type.integer(6));

        await assertResult(second, Type.integer(5));
        assert.deepStrictEqual(target.flags.get("save_calls"), Type.integer(6));
      });
    }

    it("gives badarg for a bad flag or value, with nothing set", async () => {
      adoptSlot(1);

      const target = startOn(1);

      await assertResult(startSetting(0, target.pid, Type.integer(-1)), badarg);

      await assertResult(
        startSetting(0, target.pid, Type.atom("high"), Type.atom("priority")),
        badarg,
      );

      assert.isUndefined(target.flags?.get("save_calls"));
      assert.isUndefined(target.flags?.get("priority"));
    });

    it("gives badtype for a process of another slot that has ended, also with a bad value", async () => {
      adoptSlot(1);

      const target = startOn(1);
      kill(target);

      await assertResult(startSetting(0, target.pid, Type.integer(5)), badtype);

      await assertResult(
        startSetting(0, target.pid, Type.integer(-1)),
        badtype,
      );
    });

    it("gives badtype for a process that ends by a signal sent before", async () => {
      adoptSlot(1);

      const target = startOn(1);
      let result;

      const process = startOn(0, () => {
        Erlang["exit/2"](target.pid, Type.atom("kill"));
        result = processFlag(target.pid, saveCalls, Type.integer(5));
      });

      await assertResult({process, result}, badtype);
    });

    it("gives badtype for a made-up PID of another slot", async () => {
      adoptSlot(1);

      await assertResult(
        startSetting(0, remotePid(1, 999), Type.integer(5)),
        badtype,
      );
    });

    it("gives badtype at once for a made-up PID of a slot that can't have a process, and posts nothing", () => {
      const post = sinon.spy(Threads, "post");

      const {process, result} = startSetting(0, remotePid(5), Type.integer(5));

      assert.deepStrictEqual(result, badtype);
      assert.deepStrictEqual(process.mailbox.toArray(), []);
      sinon.assert.notCalled(post);
    });

    it("posts the request to a worker and gets its message", async () => {
      const received = connectWorker(1);
      const pid = remotePid(1);
      const setting = startSetting(0, pid, Type.integer(5));

      assert.deepStrictEqual(await bodiesSoFar(received), [
        requestBody(setting.process.id, setting.result, pid, Type.integer(5)),
      ]);

      postFrom(1, {
        type: "message",
        number: setting.process.id,
        message: Serializer.serialize(
          Type.tuple([setting.result, Type.integer(3)]),
          "client",
        ),
        isPriority: false,
      });

      await assertResult(setting, Type.integer(3));
    });

    it("does what a worker requests and sends it the message", async () => {
      const received = connectWorker(1);
      const from = ProcessNumber.encode(1, 1, 3);
      const ref = referenceOf(1);
      const target = startOn(0);

      postFrom(1, requestBody(from, ref, target.pid, Type.integer(5)));
      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(target.flags.get("save_calls"), Type.integer(5));

      assert.deepStrictEqual(body, {
        type: "message",
        number: from,
        message: Serializer.serialize(
          Type.tuple([ref, Type.integer(0)]),
          "client",
        ),
        isPriority: false,
      });
    });

    it("raises when the value can't be written, with nothing posted", () => {
      adoptSlot(1);

      const target = startOn(1);
      const post = sinon.spy(Threads, "post");

      startOn(0, () => {
        assert.throws(() =>
          processFlag(target.pid, saveCalls, unwritableFun()),
        );
      });

      sinon.assert.notCalled(post);
    });

    it("raises in code that can't wait, with nothing posted, for a process of another slot only", () => {
      adoptSlot(1);

      const own = startOn(0);
      const other = startOn(1);
      const post = sinon.spy(Threads, "post");

      assert.deepStrictEqual(
        processFlag(own.pid, saveCalls, Type.integer(5)),
        Type.integer(0),
      );

      assert.throws(
        () => processFlag(other.pid, saveCalls, Type.integer(5)),
        /wait for a message/,
      );

      sinon.assert.notCalled(post);
      assert.isUndefined(other.flags?.get("save_calls"));
    });
  });

  // OTP's compiled erlang:garbage_collect/2 and erts_internal:check_process_code/3 aren't here, so the processes
  // of these tests do what they do.
  describe("erts_internal:request_system_task/3", () => {
    const inherit = Type.atom("inherit");
    const major = Type.atom("major");
    const ok = Type.atom("ok");

    const requestSystemTask = Erlang_Erts_Internal["request_system_task/3"];

    // Starts a process on the slot that requests the task of the process with the PID and then waits for
    // messages. Returns it with the ID of its request, by default a new reference.
    const startRequesting = (slot, pid, name, arg, customId = null) => {
      let id;

      const process = startOn(slot, () => {
        id = customId ?? ERTS.uniqueReference();
        const request = Type.tuple([Type.atom(name), id, arg]);

        assert.deepStrictEqual(requestSystemTask(pid, inherit, request), ok);
      });

      assert.strictEqual(process.status, "waiting");

      return {process, id, name};
    };

    const answer = (name, id, result) =>
      Type.tuple([Type.atom(name), id, Type.boolean(result)]);

    // Waits for the message with the result.
    const assertResult = async ({process, id, name}, result) => {
      await waitUntil(() => process.mailbox.length > 0);

      assert.deepStrictEqual(process.mailbox.toArray(), [
        answer(name, id, result),
      ]);
    };

    // The body of an ask with the id, whatever it is.
    const assertAsk = (body, op, args) =>
      assert.deepStrictEqual(body, {
        type: "ask",
        id: body.id,
        op: op,
        args: args.map((term) => Serializer.serialize(term, "client")),
      });

    // A PID that can be written for another thread but not read there, since the serializer's delimiter is in
    // the name of its node.
    const unreadablePid = Type.pid("a\x7Fb@host", [1, 2, 3]);

    for (const [name, op, arg, argsFor] of [
      ["garbage_collect", "isAlive", major, (pid) => [pid]],
      [
        "check_process_code",
        "checkProcessCode",
        Type.atom("lists"),
        (pid) => [pid, Type.atom("lists")],
      ],
    ]) {
      // No process here runs old code of the module.
      const isGarbageCollect = name === "garbage_collect";

      describe(name, () => {
        it("answers at once for a process of the slot's own", () => {
          adoptSlot(1);

          for (const slot of [0, 1]) {
            const target = startOn(slot);
            const {process, id} = startRequesting(slot, target.pid, name, arg);

            assert.deepStrictEqual(process.mailbox.toArray(), [
              answer(name, id, isGarbageCollect),
            ]);
          }
        });

        for (const [slot, targetSlot] of [
          [0, 1],
          [1, 0],
        ]) {
          it(`has slot ${targetSlot} answer slot ${slot}, both of this thread`, async () => {
            adoptSlot(1);

            const target = startOn(targetSlot);
            const requesting = startRequesting(slot, target.pid, name, arg);

            assert.strictEqual(requesting.process.mailbox.length, 0);

            await assertResult(requesting, isGarbageCollect);
            assert.strictEqual(target.mailbox.length, 0);
          });
        }

        for (const [description, makeId] of [
          ["a term", () => Type.list([a, Type.float(1.5)])],
          ["a fun that can't be written for another thread", unwritableFun],
          ["a PID that another thread can't read", () => unreadablePid],
          [
            "a tuple with a PID that another thread can't read",
            () => Type.tuple([a, unreadablePid]),
          ],
        ]) {
          it(`takes ${description} as the ID`, async () => {
            adoptSlot(1);

            const id = makeId();
            const target = startOn(1);

            await assertResult(
              startRequesting(0, target.pid, name, arg, id),
              isGarbageCollect,
            );
          });
        }

        it("gives false for a process of another slot that has ended", async () => {
          adoptSlot(1);

          const target = startOn(1);
          kill(target);

          await assertResult(startRequesting(0, target.pid, name, arg), false);
        });

        it("gives false for a made-up PID of another slot", async () => {
          adoptSlot(1);

          await assertResult(
            startRequesting(0, remotePid(1, 999), name, arg),
            false,
          );
        });

        it("gives false at once for a made-up PID of a slot that can't have a process, and posts nothing", () => {
          const post = sinon.spy(Threads, "post");
          const {process, id} = startRequesting(0, remotePid(5), name, arg);

          assert.deepStrictEqual(process.mailbox.toArray(), [
            answer(name, id, false),
          ]);

          sinon.assert.notCalled(post);
        });

        it("asks a worker, and gives its answer in a message", async () => {
          const received = connectWorker(1);
          const pid = remotePid(1);
          const requesting = startRequesting(0, pid, name, arg);
          const [{body}] = await receive(received, 1);

          assertAsk(body, op, argsFor(pid));

          postFrom(1, {
            type: "answer",
            id: body.id,
            status: "ok",
            content: Serializer.serialize(Type.boolean(true), "client"),
          });

          await assertResult(requesting, true);
        });

        for (const [status, content] of [
          ["error", Type.tuple([Type.atom("error"), a])],
          ["failure", "my message"],
        ]) {
          it(`gives false for an answer with the status ${status}`, async () => {
            const received = connectWorker(1);
            const requesting = startRequesting(0, remotePid(1), name, arg);
            const [{body}] = await receive(received, 1);

            postFrom(1, {
              type: "answer",
              id: body.id,
              status: status,
              content:
                status === "error"
                  ? Serializer.serialize(content, "client")
                  : content,
            });

            await assertResult(requesting, false);
          });
        }

        it("answers a worker", async () => {
          const received = connectWorker(1);
          const target = startOn(0);

          postFrom(1, {
            type: "ask",
            id: 7,
            op: op,
            args: argsFor(target.pid).map((term) =>
              Serializer.serialize(term, "client"),
            ),
          });

          const [{body}] = await receive(received, 1);

          assert.deepStrictEqual(body, {
            type: "answer",
            id: 7,
            status: "ok",
            content: Serializer.serialize(
              Type.boolean(isGarbageCollect),
              "client",
            ),
          });
        });

        it("asks the page from a worker, and gives its answer in a message", async () => {
          becomeWorker(1);
          const received = connectWorker(0, 1);
          const pid = remotePid(0);
          const requesting = startRequesting(1, pid, name, arg);
          const [{body}] = await receive(received, 1);

          assertAsk(body, op, argsFor(pid));

          postFrom(0, {
            type: "answer",
            id: body.id,
            status: "ok",
            content: Serializer.serialize(Type.boolean(true), "client"),
          });

          await assertResult(requesting, true);
        });

        it("sends nothing to a process that ended before the answer", async () => {
          adoptSlot(1);

          const target = startOn(1);
          const {process} = startRequesting(0, target.pid, name, arg);
          const handleAnswer = sinon.spy(Scheduler, "handleAnswer");
          const originalReportError = globalThis.reportError;
          globalThis.reportError = sinon.stub();

          try {
            kill(process);
            await settle(0, 1);
            await settle(1, 0);

            // Its mailbox is gone, so a message would give an error.
            sinon.assert.calledOnce(handleAnswer);
            sinon.assert.notCalled(globalThis.reportError);
            assert.strictEqual(process.mailbox, null);
          } finally {
            globalThis.reportError = originalReportError;
          }
        });

        it("gives the result after what the process sent before", async () => {
          adoptSlot(1);

          const target = startOn(1);
          const requesting = startRequesting(0, target.pid, name, arg);

          // Before the slot of the process has handled the request.
          actingFor(1, () => Scheduler.send(requesting.process.pid, b));

          await waitUntil(() => requesting.process.mailbox.length === 2);

          assert.deepStrictEqual(requesting.process.mailbox.toArray(), [
            b,
            answer(name, requesting.id, isGarbageCollect),
          ]);
        });

        it("raises for a bad request, with nothing posted", () => {
          adoptSlot(1);

          const target = startOn(1);
          const post = sinon.spy(Threads, "post");
          const request = Type.tuple([Type.atom(name), a, Type.integer(1)]);

          assert.throws(() => requestSystemTask(target.pid, inherit, request));

          sinon.assert.notCalled(post);
        });
      });
    }

    it("garbage_collect answers at once in code that can't wait, from what this thread knows, and posts nothing", () => {
      adoptSlot(1);

      const process = Scheduler.current();
      const {pid} = startOn(1);
      const post = sinon.spy(Threads, "post");

      for (const [target, id] of [
        [pid, a],
        [remotePid(1, 999), b],
      ]) {
        assert.deepStrictEqual(
          requestSystemTask(
            target,
            inherit,
            Type.tuple([Type.atom("garbage_collect"), id, major]),
          ),
          ok,
        );
      }

      assert.deepStrictEqual(process.mailbox.toArray(), [
        answer("garbage_collect", a, true),
        answer("garbage_collect", b, false),
      ]);

      sinon.assert.notCalled(post);
    });

    it("check_process_code asks in code that can't wait too", async () => {
      adoptSlot(1);

      const process = Scheduler.current();
      const name = "check_process_code";

      assert.deepStrictEqual(
        requestSystemTask(
          startOn(1).pid,
          inherit,
          Type.tuple([Type.atom(name), a, b]),
        ),
        ok,
      );

      assert.strictEqual(process.mailbox.length, 0);
      await assertResult({process, id: a, name}, false);
    });

    it("garbage_collect gives false for a process that ends by a signal sent before", async () => {
      adoptSlot(1);

      const target = startOn(1);
      const id = Type.integer(1);

      const process = startOn(0, () => {
        Erlang["exit/2"](target.pid, Type.atom("kill"));

        requestSystemTask(
          target.pid,
          inherit,
          Type.tuple([Type.atom("garbage_collect"), id, major]),
        );
      });

      await assertResult({process, id, name: "garbage_collect"}, false);
    });

    describe("check_process_code with the code table", () => {
      const originalCodeTable = ERTS.codeTable;
      const module = Type.atom("my_module");

      afterEach(() => {
        ERTS.codeTable = originalCodeTable;
      });

      it("asks the code table of the process's thread", async () => {
        adoptSlot(1);

        const target = startOn(1);
        const other = startOn(1);

        ERTS.codeTable = {
          isInOldCode: (process, name) =>
            process === target && name === "my_module",
        };

        const check = (pid, checkedModule) =>
          startRequesting(0, pid, "check_process_code", checkedModule);

        await assertResult(check(target.pid, module), true);
        await assertResult(check(target.pid, a), false);
        await assertResult(check(other.pid, module), false);
      });

      it("gives false on a thread without it", async () => {
        adoptSlot(1);
        ERTS.codeTable = null;

        await assertResult(
          startRequesting(0, startOn(1).pid, "check_process_code", module),
          false,
        );
      });
    });
  });

  describe("erts_internal:suspend_process/2 and erlang:resume_process/1", () => {
    const asynchronous = Type.atom("asynchronous");
    const badarg = Type.atom("badarg");
    const no = Type.boolean(false);
    const suspended = Type.atom("suspended");
    const tag = Type.atom("my_tag");
    const tagged = Type.tuple([asynchronous, tag]);
    const unlessSuspending = Type.atom("unless_suspending");
    const yes = Type.boolean(true);

    const resumeProcess = Erlang["resume_process/1"];

    const suspend = (pid, ...options) =>
      Erlang_Erts_Internal["suspend_process/2"](pid, Type.list(options));

    const runSuspend = (process, pid, ...options) =>
      runIn(process, () => suspend(pid, ...options));

    const assertResumes = (process, pid) =>
      assert.deepStrictEqual(
        runIn(process, () => resumeProcess(pid)),
        yes,
      );

    const assertCantResume = (process, pid) =>
      runIn(process, () => {
        assertBoxedError(
          () => resumeProcess(pid),
          "ArgumentError",
          buildArgumentErrorMsg(1, "process is not suspended or is not alive"),
        );
      });

    const suspendCount = (process, target) =>
      process.suspending?.get(target.id)?.count ?? 0;

    // Everything sent both ways between the slots 0 and 1 of this thread has come then, with the answers.
    const settleBoth = async () => {
      await settle(0, 1);
      await settle(1, 0);
      await settle(0, 1);
    };

    // Suspends the process for the suspender, and returns once its slot has answered.
    const suspendAndSettle = async (process, target) => {
      const ref = runSuspend(process, target.pid);
      await settleBoth();

      assert.deepStrictEqual(drainMailbox(process), [Type.tuple([ref, yes])]);
    };

    const suspendAskBody = (id, pid, fromPid) => ({
      type: "ask",
      id: id,
      op: "suspend",
      args: [pid, fromPid].map((term) => Serializer.serialize(term, "client")),
    });

    const answerBody = (id, term) => ({
      type: "answer",
      id: id,
      status: "ok",
      content: Serializer.serialize(term, "client"),
    });

    it("suspends at once for a process of the slot's own", () => {
      adoptSlot(1);

      for (const slot of [0, 1]) {
        const target = startOn(slot);
        let result;

        const process = startOn(slot, () => {
          result = suspend(target.pid);
        });

        assert.deepStrictEqual(result, yes);
        assert.isNotNull(target.suspendedBy);

        actingFor(slot, () => assertResumes(process, target.pid));
        assert.isNull(target.suspendedBy);
      }
    });

    for (const [slot, targetSlot] of [
      [0, 1],
      [1, 0],
    ]) {
      it(`has slot ${targetSlot} suspend it for slot ${slot}, both of this thread`, async () => {
        adoptSlot(1);

        const target = startOn(targetSlot);
        let ref;

        const process = startOn(slot, () => {
          ref = suspend(target.pid);
        });

        assert.isTrue(Type.isReference(ref));
        assert.isNull(target.suspendedBy);

        await settleBoth();

        assert.deepStrictEqual(drainMailbox(process), [Type.tuple([ref, yes])]);
        assert.isTrue(target.suspendedBy.has(process.id));

        actingFor(slot, () => assertResumes(process, target.pid));
        await settleBoth();

        assert.isNull(target.suspendedBy);
        actingFor(slot, () => assertCantResume(process, target.pid));
      });
    }

    it("keeps the process from running until the resume has come", async () => {
      adoptSlot(1);

      const process = startOn(0);
      const target = startOn(1);
      await suspendAndSettle(process, target);

      Scheduler.resume(target);
      Scheduler.run();
      assert.isNull(target.exitReason);

      assertResumes(process, target.pid);
      await waitUntil(() => target.exitReason !== null);
    });

    it("counts nested suspends, and sends only the first suspend and the last resume", async () => {
      adoptSlot(1);

      const process = startOn(0);
      const target = startOn(1);
      await suspendAndSettle(process, target);

      const post = sinon.spy(Threads, "post");

      assert.deepStrictEqual(runSuspend(process, target.pid), yes);
      assert.deepStrictEqual(
        runSuspend(process, target.pid, asynchronous),
        yes,
      );
      assert.strictEqual(suspendCount(process, target), 3);

      assertResumes(process, target.pid);
      assertResumes(process, target.pid);
      sinon.assert.notCalled(post);

      assertResumes(process, target.pid);
      sinon.assert.calledOnce(post);

      assertCantResume(process, target.pid);
      assert.deepStrictEqual(drainMailbox(process), []);

      await settleBoth();
      assert.isNull(target.suspendedBy);
    });

    it("goes on once processes of both slots have resumed it", async () => {
      adoptSlot(1);

      const process = startOn(0);
      const target = startOn(1);
      const other = startOn(1);

      Scheduler.suspend(other, target);
      await suspendAndSettle(process, target);

      assertResumes(process, target.pid);
      await settleBoth();
      assert.isNotNull(target.suspendedBy);

      Scheduler.unsuspend(other, target);
      assert.isNull(target.suspendedBy);
    });

    it("waits for the answer on a suspend before the first one is confirmed too", async () => {
      adoptSlot(1);

      const process = startOn(0);
      const target = startOn(1);

      const ref1 = runSuspend(process, target.pid);
      const ref2 = runSuspend(process, target.pid);

      await settleBoth();

      assert.deepStrictEqual(drainMailbox(process), [
        Type.tuple([ref1, yes]),
        Type.tuple([ref2, yes]),
      ]);

      assert.strictEqual(suspendCount(process, target), 2);
      assert.strictEqual(target.suspendedBy.size, 1);
    });

    describe("unless_suspending", () => {
      it("suspends a process that the caller doesn't suspend", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);
        Scheduler.suspend(startOn(1), target);

        const ref = runSuspend(process, target.pid, unlessSuspending);
        await settleBoth();

        assert.deepStrictEqual(drainMailbox(process), [Type.tuple([ref, yes])]);
        assert.strictEqual(suspendCount(process, target), 1);
      });

      it("gives false at once for one that the caller suspends, confirmed or not", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);
        runSuspend(process, target.pid, asynchronous);

        const post = sinon.spy(Threads, "post");

        for (const options of [
          [unlessSuspending],
          [unlessSuspending, asynchronous],
        ]) {
          assert.deepStrictEqual(
            runSuspend(process, target.pid, ...options),
            no,
          );
        }

        sinon.assert.notCalled(post);
        await settleBoth();
        post.resetHistory();

        assert.deepStrictEqual(
          runSuspend(process, target.pid, unlessSuspending),
          no,
        );

        assert.deepStrictEqual(
          runSuspend(process, target.pid, unlessSuspending, tagged),
          no,
        );

        sinon.assert.notCalled(post);
        assert.strictEqual(suspendCount(process, target), 1);

        assert.deepStrictEqual(drainMailbox(process), [
          Type.tuple([tag, suspended]),
        ]);
      });

      it("sends the reply of a tag once an unconfirmed suspend is confirmed", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);
        runSuspend(process, target.pid, asynchronous);

        assert.deepStrictEqual(
          runSuspend(process, target.pid, unlessSuspending, tagged),
          no,
        );

        assert.deepStrictEqual(drainMailbox(process), []);
        await settleBoth();

        assert.deepStrictEqual(drainMailbox(process), [
          Type.tuple([tag, suspended]),
        ]);

        assert.strictEqual(suspendCount(process, target), 1);
      });
    });

    describe("asynchronous", () => {
      it("gives true at once and sends nothing without a tag", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        assert.deepStrictEqual(
          runSuspend(process, target.pid, asynchronous),
          yes,
        );

        await settleBoth();

        assert.deepStrictEqual(drainMailbox(process), []);
        assert.isNotNull(target.suspendedBy);
      });

      it("sends the reply with any tag, also one that can't be written for another thread", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        for (const term of [tag, unwritableFun()]) {
          const option = Type.tuple([asynchronous, term]);

          assert.deepStrictEqual(runSuspend(process, target.pid, option), yes);
          await settleBoth();

          assert.deepStrictEqual(drainMailbox(process), [
            Type.tuple([term, suspended]),
          ]);
        }
      });

      it("sends the reply after a resume too, with the process going on", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        runSuspend(process, target.pid, tagged);
        assertResumes(process, target.pid);
        assertCantResume(process, target.pid);

        await settleBoth();

        assert.deepStrictEqual(drainMailbox(process), [
          Type.tuple([tag, suspended]),
        ]);

        assert.isNull(target.suspendedBy);
        assertCantResume(process, target.pid);
      });

      it("keeps a suspend made after a resume, before the first answer", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        runSuspend(process, target.pid, asynchronous);
        assertResumes(process, target.pid);
        runSuspend(process, target.pid, asynchronous);

        await settleBoth();

        assert.strictEqual(suspendCount(process, target), 1);
        assert.isTrue(target.suspendedBy.has(process.id));

        assertResumes(process, target.pid);
        await settleBoth();
        assert.isNull(target.suspendedBy);
      });
    });

    for (const [description, makePid] of [
      [
        "a process of another slot that has ended",
        () => {
          const target = startOn(1);
          kill(target);

          return target.pid;
        },
      ],
      ["a made-up PID of another slot", () => remotePid(1, 999)],
    ]) {
      it(`gives badarg for ${description}`, async () => {
        adoptSlot(1);

        const process = startOn(0);
        const pid = makePid();

        for (const options of [[], [unlessSuspending]]) {
          const ref = runSuspend(process, pid, ...options);
          await settleBoth();

          assert.deepStrictEqual(drainMailbox(process), [
            Type.tuple([ref, badarg]),
          ]);
        }

        assert.deepStrictEqual(runSuspend(process, pid, asynchronous), yes);
        await settleBoth();
        assert.deepStrictEqual(drainMailbox(process), []);

        assert.deepStrictEqual(runSuspend(process, pid, tagged), yes);
        await settleBoth();
        assert.deepStrictEqual(drainMailbox(process), [
          Type.tuple([tag, badarg]),
        ]);

        assert.strictEqual(process.suspending.size, 0);
        assertCantResume(process, pid);
      });
    }

    it("counts a made-up PID of a slot that can't have a process as ended, and posts nothing", () => {
      const process = startOn(0);
      const pid = remotePid(5);
      const post = sinon.spy(Threads, "post");

      assert.deepStrictEqual(runSuspend(process, pid), badarg);
      assert.deepStrictEqual(runSuspend(process, pid, tagged), yes);

      assert.deepStrictEqual(drainMailbox(process), [
        Type.tuple([tag, badarg]),
      ]);

      assertCantResume(process, pid);
      sinon.assert.notCalled(post);
    });

    it("can't resume a process that only another one suspends", async () => {
      adoptSlot(1);

      const target = startOn(1);
      await suspendAndSettle(startOn(0), target);

      const post = sinon.spy(Threads, "post");

      assertCantResume(startOn(0), target.pid);
      sinon.assert.notCalled(post);
      assert.isNotNull(target.suspendedBy);
    });

    describe("when a process with a made-up PID starts between two asks", () => {
      const answerWith = async (received, results) => {
        const asks = (await bodiesSoFar(received)).filter(
          ({type}) => type === "ask",
        );

        asks.forEach(({id}, index) =>
          postFrom(1, answerBody(id, results[index])),
        );

        await settleFrom(1);
      };

      const entryOf = (process) =>
        process.suspending.get(ProcessNumber.encode(1, 1, 3));

      it("the failed suspend doesn't count, and the other can be resumed", async () => {
        const received = connectWorker(1);
        const process = startOn(0);
        const pid = remotePid(1);

        runSuspend(process, pid, tagged);
        runSuspend(process, pid, tagged);
        await answerWith(received, [no, yes]);

        assert.deepStrictEqual(drainMailbox(process), [
          Type.tuple([tag, badarg]),
          Type.tuple([tag, suspended]),
        ]);

        assert.strictEqual(entryOf(process).count, 1);

        assertResumes(process, pid);
        assertCantResume(process, pid);

        const bodies = await bodiesSoFar(received);
        assert.strictEqual(bodies.at(-1).type, "resume");
      });

      it("a suspend is left to resume after a resume before the answers", async () => {
        const received = connectWorker(1);
        const process = startOn(0);
        const pid = remotePid(1);

        runSuspend(process, pid, asynchronous);
        runSuspend(process, pid, asynchronous);
        assertResumes(process, pid);
        await answerWith(received, [no, yes]);

        assert.strictEqual(entryOf(process).count, 1);
        assertResumes(process, pid);
      });

      it("a suspend is left to resume when the later ask was for a reply only", async () => {
        const received = connectWorker(1);
        const process = startOn(0);
        const pid = remotePid(1);

        runSuspend(process, pid, asynchronous);
        runSuspend(process, pid, unlessSuspending, tagged);
        await answerWith(received, [no, yes]);

        assert.strictEqual(entryOf(process).count, 1);
        assertResumes(process, pid);
      });

      it("a failed ask that was for a reply only takes no suspend away", async () => {
        const received = connectWorker(1);
        const process = startOn(0);
        const pid = remotePid(1);

        runSuspend(process, pid, asynchronous);
        runSuspend(process, pid, unlessSuspending, tagged);
        runSuspend(process, pid, asynchronous);
        runSuspend(process, pid, asynchronous);
        await answerWith(received, [no, no, yes, yes]);

        assert.strictEqual(entryOf(process).count, 2);
      });

      it("no suspend is left when all asks fail", async () => {
        const received = connectWorker(1);
        const process = startOn(0);
        const pid = remotePid(1);

        runSuspend(process, pid, asynchronous);
        runSuspend(process, pid, unlessSuspending, tagged);
        runSuspend(process, pid, asynchronous);
        await answerWith(received, [no, no, no]);

        assert.isUndefined(entryOf(process));
        assertCantResume(process, pid);
      });
    });

    it("leaves nothing suspended when one of two processes that suspend each other ends", async () => {
      adoptSlot(1);

      const process = startOn(0);
      const other = startOn(1);

      // A suspended process doesn't run, so both have to ask first.
      runSuspend(process, other.pid, asynchronous);
      actingFor(1, () => runSuspend(other, process.pid, asynchronous));
      await settleBoth();

      assert.isNotNull(process.suspendedBy);
      assert.isNotNull(other.suspendedBy);

      kill(process);
      await settleBoth();

      assert.isNull(other.suspendedBy);
      assert.strictEqual(other.suspending.size, 0);
    });

    it("suspends and resumes the page's root process for a worker", async () => {
      const received = connectWorker(1);
      const from = ProcessNumber.encode(1, 1, 3);
      const root = Scheduler.current();

      postFrom(1, suspendAskBody(7, root.pid, remotePid(1)));
      await settleFrom(1);

      assert.deepStrictEqual(await bodiesSoFar(received), [answerBody(7, yes)]);
      assert.isTrue(root.suspendedBy.has(from));

      postFrom(1, {type: "resume", number: root.id, from: from});
      await settleFrom(1);
      assert.isNull(root.suspendedBy);
    });

    describe("when the suspended process ends", () => {
      it("before the ask arrives, no suspend is left", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        const ref = runSuspend(process, target.pid);
        kill(target);
        await settleBoth();

        assert.deepStrictEqual(drainMailbox(process), [
          Type.tuple([ref, badarg]),
        ]);

        assertCantResume(process, target.pid);
      });

      it("between two asks, no suspend is left", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        runSuspend(process, target.pid, tagged);
        await settle(0, 1);
        runSuspend(process, target.pid, tagged);
        kill(target);
        await settleBoth();

        assert.deepStrictEqual(drainMailbox(process), [
          Type.tuple([tag, suspended]),
          Type.tuple([tag, badarg]),
        ]);

        assertCantResume(process, target.pid);
      });

      it("its suspenders on other slots have no suspend left", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        await suspendAndSettle(process, target);
        runSuspend(process, target.pid);

        kill(target);
        assert.isNull(target.suspendedBy);
        await settleBoth();

        assert.strictEqual(suspendCount(process, target), 0);
        assert.deepStrictEqual(drainMailbox(process), []);
        assertCantResume(process, target.pid);
      });

      it("the suspend is gone when the DOWN message comes", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        runIn(process, () =>
          Erlang["monitor/2"](Type.atom("process"), target.pid),
        );

        await suspendAndSettle(process, target);

        let countAtDown = null;

        sinon.stub(process.mailbox, "add").callsFake(() => {
          countAtDown = suspendCount(process, target);
        });

        kill(target);
        await waitUntil(() => countAtDown !== null);

        assert.strictEqual(countAtDown, 0);
      });
    });

    describe("when the suspender ends", () => {
      it("its suspends on other slots are gone", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);

        await suspendAndSettle(process, target);
        runSuspend(process, target.pid);

        kill(process);
        await settleBoth();

        assert.isNull(target.suspendedBy);
      });

      it("a suspend without an answer yet is gone too, and the answer does nothing", async () => {
        adoptSlot(1);

        const process = startOn(0);
        const target = startOn(1);
        const handleAnswer = sinon.spy(Scheduler, "handleAnswer");
        runSuspend(process, target.pid, tagged);

        kill(process);
        await settleBoth();

        sinon.assert.calledOnce(handleAnswer);
        assert.isUndefined(handleAnswer.firstCall.exception);

        assert.isNull(target.suspendedBy);
      });
    });

    it("asks a worker, and tells it about the last resume", async () => {
      const received = connectWorker(1);
      const process = startOn(0);
      const pid = remotePid(1);
      const ref = runSuspend(process, pid);
      const [{body}] = await receive(received, 1);

      assert.deepStrictEqual(body, suspendAskBody(body.id, pid, process.pid));

      postFrom(1, answerBody(body.id, yes));
      await waitUntil(() => process.mailbox.length > 0);
      assert.deepStrictEqual(drainMailbox(process), [Type.tuple([ref, yes])]);

      assertResumes(process, pid);

      assert.deepStrictEqual((await bodiesSoFar(received)).slice(1), [
        {
          type: "resume",
          number: ProcessNumber.encode(1, 1, 3),
          from: process.id,
        },
      ]);
    });

    it("gives badarg when the answer is an error", async () => {
      const received = connectWorker(1);
      const process = startOn(0);
      const ref = runSuspend(process, remotePid(1));
      const [{body}] = await receive(received, 1);

      postFrom(1, {
        type: "answer",
        id: body.id,
        status: "failure",
        content: "my message",
      });

      await waitUntil(() => process.mailbox.length > 0);

      assert.deepStrictEqual(drainMailbox(process), [
        Type.tuple([ref, badarg]),
      ]);

      assert.strictEqual(process.suspending.size, 0);
    });

    it("suspends and resumes for a worker, and tells it about the end", async () => {
      const received = connectWorker(1);
      const from = ProcessNumber.encode(1, 1, 3);
      const fromPid = remotePid(1);
      const target = startOn(0);

      postFrom(1, suspendAskBody(7, target.pid, fromPid));
      await settleFrom(1);

      assert.deepStrictEqual(await bodiesSoFar(received), [answerBody(7, yes)]);
      assert.deepStrictEqual([...target.suspendedBy], [from]);

      postFrom(1, {type: "resume", number: target.id, from: from});
      await settleFrom(1);
      assert.isNull(target.suspendedBy);

      postFrom(1, suspendAskBody(8, target.pid, fromPid));
      await settleFrom(1);
      kill(target);

      assert.deepStrictEqual((await bodiesSoFar(received)).slice(1), [
        answerBody(8, yes),
        {type: "suspendEnd", number: from, from: target.id},
      ]);
    });

    it("suspends the page's process from a worker", async () => {
      becomeWorker(1);
      const received = connectWorker(0, 1);
      const pid = remotePid(0);
      let ref;

      const process = startOn(1, () => {
        ref = suspend(pid);
      });

      const [{body}] = await receive(received, 1);
      assert.deepStrictEqual(body, suspendAskBody(body.id, pid, process.pid));

      postFrom(0, answerBody(body.id, yes));
      await waitUntil(() => process.mailbox.length > 0);
      assert.deepStrictEqual(drainMailbox(process), [Type.tuple([ref, yes])]);

      postFrom(0, {
        type: "suspendEnd",
        number: process.id,
        from: ProcessNumber.encode(0, 0, 3),
      });

      await settleFrom(0);
      assert.strictEqual(process.suspending.size, 0);
    });

    it("does nothing for a resume or an end that comes late", async () => {
      connectWorker(1);

      const from = ProcessNumber.encode(1, 1, 3);
      const live = startOn(0);
      const ended = startOn(0);
      kill(ended);

      for (const type of ["resume", "suspendEnd"]) {
        for (const {id} of [live, ended]) {
          postFrom(1, {type: type, number: id, from: from});
        }
      }

      await settleFrom(1);

      assert.isNull(live.suspendedBy);
      assert.isNull(live.exitReason);
    });

    it("raises in code that can't wait only when it has to wait, with nothing done", async () => {
      adoptSlot(1);

      const root = Scheduler.current();
      const target = startOn(1);
      const post = sinon.spy(Threads, "post");

      assert.throws(() => suspend(target.pid), /wait for a message/);
      sinon.assert.notCalled(post);
      assert.strictEqual(suspendCount(root, target), 0);

      assert.deepStrictEqual(suspend(target.pid, asynchronous), yes);
      await settleBoth();

      assert.deepStrictEqual(suspend(target.pid), yes);
      assert.deepStrictEqual(suspend(target.pid, unlessSuspending), no);
      assert.strictEqual(suspendCount(root, target), 2);

      assert.deepStrictEqual(resumeProcess(target.pid), yes);
      assert.deepStrictEqual(resumeProcess(target.pid), yes);
      await settleBoth();

      assert.isNull(target.suspendedBy);
    });

    it("pauses the timers of the process, and sends it on with the time left", async () => {
      adoptSlot(1);

      const process = startOn(0);
      const target = startOn(1);
      const ref = ERTS.uniqueReference();

      actingFor(1, () => Scheduler.startTimer(ref, target.pid, a, 60_000));
      await suspendAndSettle(process, target);

      const left = actingFor(1, () => Scheduler.readTimer(ref));
      await new Promise((resolve) => setTimeout(resolve, 20));
      assert.strictEqual(
        actingFor(1, () => Scheduler.readTimer(ref)),
        left,
      );

      assertResumes(process, target.pid);
      await settleBoth();
      await new Promise((resolve) => setTimeout(resolve, 20));
      assert.isBelow(
        actingFor(1, () => Scheduler.readTimer(ref)),
        left,
      );
    });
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
