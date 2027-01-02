"use strict";

import {
  assert,
  assertBoxedError,
  assertCallbackCantWaitError,
  assertConsoleErrorReported,
  assertRaisedReason,
  buildCantWaitHereErrorMsg,
  buildFunctionClauseErrorMsg,
  buildMultiArgumentErrorMsg,
  collectGarbage,
  defineInspectFixture,
  defineRuntimeGlobals,
  sinon,
  syncFunFixture,
  waitForEventLoop,
  waitingFunFixture,
} from "../support/helpers.mjs";

import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Deserializer from "../../../assets/js/deserializer.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import * as Elixir_ErlangError from "../../../assets/js/elixir/erlang_error.mjs";
import * as Elixir_IO from "../../../assets/js/elixir/io.mjs";
import * as Elixir_Macro from "../../../assets/js/elixir/macro.mjs";
import * as Elixir_Module_ParallelChecker from "../../../assets/js/elixir/module/parallel_checker.mjs";
import * as Elixir_Task from "../../../assets/js/elixir/task.mjs";
import EtsTables from "../../../assets/js/erts/ets_tables.mjs";
import GlobalNames from "../../../assets/js/erts/global_names.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import JsError from "../../../assets/js/errors/js_error.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import ProcessDictionary from "../../../assets/js/erts/process_dictionary.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import ProcessNumber from "../../../assets/js/erts/process_number.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import StandardDevices from "../../../assets/js/erts/standard_devices.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";
import {unbox} from "../../../assets/js/elixir/hologram/js.mjs";

defineRuntimeGlobals();

const state = Scheduler.state;
const x = state.x;

// The label buildCaller() pushes a continuation that catches errors with.
const CATCHER_LABEL = 7;

// Returns its argument.
function identity() {
  return state.stack.pop();
}

// Lets the scheduled microtasks run.
function nextMacrotask() {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

// Pauses, then returns the value it's resumed with.
function pauser() {
  return Scheduler.pause(identity);
}

// Makes the loop throw right after it switched the process in, before it runs anything of it.
function breakSwitch(process) {
  const {dictionary} = process;

  Object.defineProperty(process, "dictionary", {
    get: () => dictionary,
    set: () => {
      throw new Error("boom");
    },
  });
}

function buildFrame(functionName) {
  return {
    module: "MyModule",
    function: functionName,
    arityOrArgs: 0,
    file: null,
    line: null,
    errorInfo: null,
    hidden: false,
  };
}

// Returns a block that calls the function with the given entry block and continues with the
// continuation, with saved values below it on the stack. A continuation that catches errors is
// pushed with a label.
function buildCaller(entry, continuation, saved = []) {
  return () => {
    state.stack.push(...saved, continuation);

    if (continuation.catches) {
      state.stack.push(CATCHER_LABEL);
    }

    return entry;
  };
}

// Returns a continuation that catches errors and returns {caught: <the error>}, or
// {returned: <the result>} when its callee returns.
function buildCatcher() {
  const catcher = (stack, _label, thrown) => {
    x[0] = thrown === undefined ? {returned: x[0]} : {caught: thrown};
    return stack.pop();
  };

  catcher.catches = true;

  return catcher;
}

// Returns a promise with the functions that settle it.
function buildDeferred() {
  const deferred = {};

  deferred.promise = new Promise((resolve, reject) => {
    deferred.resolve = resolve;
    deferred.reject = reject;
  });

  return deferred;
}

// Returns a block that throws the given error.
function buildThrower(error) {
  return () => {
    throw error;
  };
}

function clientPid(id, serial = 0) {
  return Type.pid(NodeTable.CLIENT_NODE, [
    id,
    serial,
    NodeTable.clientCreation,
  ]);
}

// Returns a function that can pause, with the given entry block, as start() takes it.
function pausable(entry) {
  return {entry};
}

// Returns a block that receives the first message the predicate accepts and returns it, waiting for
// a new message when none matches. Each message it looks at is pushed to seen.
function receiver(predicate, seen = []) {
  function loop() {
    const message = Scheduler.peekMessage();

    if (message === undefined) {
      return Scheduler.waitForMessage(loop);
    }

    seen.push(message);

    if (predicate(message)) {
      Scheduler.removeMessage();
      x[0] = message;
      return state.stack.pop();
    }

    Scheduler.nextMessage();
    return loop;
  }

  return loop;
}

// Spawns a process that runs the block, and runs it until it waits.
function spawnWaiting(entry, args = []) {
  const process = Scheduler.spawn(entry, args);
  Scheduler.run();
  assert.strictEqual(process.status, "waiting");

  return process;
}

// Calls the function, which has to raise that it can't do the action where it can't wait.
function assertCantWait(fun, action) {
  assertBoxedError(
    fun,
    "Hologram.MisuseError",
    buildCantWaitHereErrorMsg(action),
  );
}

// Checks that the error is a Hologram.JSError with the name (null for none), and the message when it's
// given.
function assertJsError(error, name, message) {
  assert.isTrue(HologramBoxedError.isError(error));

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const struct = error.value;
  const field = (key) => Type.mapGet(struct, Type.atom(key));

  assert.isTrue(Type.isStruct(struct, "Hologram.JSError"));

  assert.deepStrictEqual(
    field("name"),
    name === null ? Type.nil() : Type.bitstring(name),
  );

  if (message !== undefined) {
    assert.deepStrictEqual(field("message"), Type.bitstring(message));
  }
}

// Calls the function, which has to throw, and returns the error.
function thrownBy(fun) {
  try {
    fun();
  } catch (error) {
    return error;
  }

  return assert.fail("nothing was thrown");
}

describe("Scheduler", () => {
  let consoleErrorStub;

  beforeEach(() => {
    Scheduler.reset();
    CallStack.reset();

    // A failed process logs its error.
    consoleErrorStub = sinon.stub(console, "error");
  });

  afterEach(() => {
    sinon.restore();
  });

  it("runs a function that returns its argument", () => {
    const process = Scheduler.spawn(identity, [123]);

    Scheduler.run();

    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, 123);
    assert.isNull(process.error);
    assert.isNull(process.stack);
    assert.isNull(process.next);
    assert.isNull(process.x);
  });

  it("calls a function and continues with its result", () => {
    // Returns x0 + 1.
    function callee() {
      x[0] = x[0] + 1;
      return state.stack.pop();
    }

    // Returns x0 * 10 + callee(x1).
    function caller() {
      state.stack.push(x[0], callerContinuation);
      x[0] = x[1];
      return callee;
    }

    function callerContinuation() {
      const saved = state.stack.pop();
      x[0] = saved * 10 + x[0];
      return state.stack.pop();
    }

    const process = Scheduler.spawn(caller, [4, 7]);

    Scheduler.run();

    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, 48);
  });

  it("runs deep body recursion without growing the JS stack", () => {
    // sum(n) = n + sum(n - 1), sum(0) = 0
    function sum() {
      const n = x[0];

      if (n === 0) {
        return state.stack.pop();
      }

      state.stack.push(n, sumContinuation);
      x[0] = n - 1;
      return sum;
    }

    function sumContinuation() {
      const n = state.stack.pop();
      x[0] = n + x[0];
      return state.stack.pop();
    }

    const process = Scheduler.spawn(sum, [100_000]);

    Scheduler.run();

    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, 5_000_050_000);
  });

  it("fails a process whose block throws and runs the other processes", () => {
    const error = new Error("my error");

    function thrower() {
      throw error;
    }

    const process1 = Scheduler.spawn(thrower, []);
    const process2 = Scheduler.spawn(identity, [2]);

    assert.doesNotThrow(() => Scheduler.run());

    assert.strictEqual(process1.status, "failed");
    assert.strictEqual(process1.error, error);
    assert.isNull(process1.result);
    assert.isNull(process1.stack);

    assert.strictEqual(process2.status, "done");
    assert.strictEqual(process2.result, 2);
  });

  it("fails a process whose block returns null without pausing or ending it", () => {
    const process = Scheduler.spawn(() => null, []);

    Scheduler.run();

    assert.strictEqual(process.status, "failed");
    assert.instanceOf(process.error, HologramInterpreterError);

    assert.strictEqual(
      process.error.message,
      "a block returned null without pausing or ending its process",
    );

    assert.isNull(process.stack);
  });

  it("fails a process whose block returns undefined without pausing or ending it", () => {
    const process = Scheduler.spawn(() => {}, []);

    Scheduler.run();

    assert.strictEqual(process.status, "failed");
    assert.instanceOf(process.error, HologramInterpreterError);

    assert.strictEqual(
      process.error.message,
      "a block returned undefined without pausing or ending its process",
    );

    assert.isNull(process.stack);
  });

  it("runs a process spawned from a running block in the same run, after the current one", () => {
    const log = [];
    let spawned = null;

    function logArg() {
      log.push(x[0]);
      return state.stack.pop();
    }

    function spawner() {
      log.push(x[0]);
      spawned = Scheduler.spawn(logArg, ["b"]);
      log.push(x[0]);
      return state.stack.pop();
    }

    const process = Scheduler.spawn(spawner, ["a"]);

    Scheduler.run();

    assert.deepStrictEqual(log, ["a", "a", "b"]);
    assert.strictEqual(process.status, "done");
    assert.strictEqual(process.result, "a");
    assert.strictEqual(spawned.status, "done");
    assert.strictEqual(spawned.result, "b");
  });

  it("returns at once from a run called inside a running block", () => {
    const log = [];

    function logArg() {
      log.push(x[0]);
      return state.stack.pop();
    }

    function nestedRunner() {
      Scheduler.spawn(logArg, ["b"]);
      Scheduler.run();
      log.push("a");
      return state.stack.pop();
    }

    const process1 = Scheduler.spawn(nestedRunner, []);
    const process2 = Scheduler.spawn(logArg, ["c"]);

    Scheduler.run();

    assert.deepStrictEqual(log, ["a", "c", "b"]);
    assert.strictEqual(process1.status, "done");
    assert.strictEqual(process2.status, "done");
  });

  it("sets the running process and its stack in state while a block runs", () => {
    let seenProcess = null;
    let seenStack = null;

    function inspector() {
      seenProcess = state.process;
      seenStack = state.stack;
      return state.stack.pop();
    }

    const process = Scheduler.spawn(inspector, []);
    const stack = process.stack;

    Scheduler.run();

    assert.strictEqual(seenProcess, process);
    assert.strictEqual(seenStack, stack);
    assert.isNull(state.process);
    assert.isNull(state.stack);
  });

  it("keeps the run queue FIFO past its compaction", () => {
    const log = [];

    function logArg() {
      log.push(x[0]);
      return state.stack.pop();
    }

    // The first process spawns more while the queue is drained, so the head passes half of the
    // queue with processes still queued behind it.
    function spawner() {
      for (let i = 1; i <= 10; ++i) {
        Scheduler.spawn(logArg, [i]);
      }

      return state.stack.pop();
    }

    Scheduler.spawn(spawner, []);

    for (let i = 11; i <= 20; ++i) {
      Scheduler.spawn(logArg, [i]);
    }

    Scheduler.run();

    assert.deepStrictEqual(
      log,
      [11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
    );
  });

  it("drops the registers an earlier process of the same run left behind", () => {
    let seenLength = null;
    let seenX1 = null;

    function inspector() {
      seenLength = x.length;
      seenX1 = x[1];
      return state.stack.pop();
    }

    Scheduler.spawn(identity, [1, 2, 3]);
    Scheduler.spawn(inspector, [4]);

    Scheduler.run();

    assert.strictEqual(seenLength, 1);
    assert.isUndefined(seenX1);
  });

  it("clears the registers when the loop ends", () => {
    Scheduler.spawn(identity, [1, 2]);

    Scheduler.run();

    assert.strictEqual(state.x, x);
    assert.strictEqual(x.length, 0);
  });

  describe("portEntry()", () => {
    const a = Type.atom("a");
    const b = Type.atom("b");

    const error = new HologramBoxedError(Type.atom("my_reason"));

    const buildEntry = (port, arity) =>
      Scheduler.portEntry("my_module", "my_port", arity, port);

    it("calls the port with as many registers as its arity and returns the promise's term", async () => {
      const port = sinon.spy(async (left, right) => Type.tuple([right, left]));

      const process = spawnWaiting(buildEntry(port, 2), [a, b, "x2"]);
      await nextMacrotask();

      sinon.assert.calledOnceWithExactly(port, a, b);
      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.tuple([b, a]));
    });

    it("throws the error of a rejected promise to the caller", async () => {
      const entry = buildEntry(() => Promise.reject(error), 0);
      const process = spawnWaiting(buildCaller(entry, buildCatcher()));

      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);
    });

    it("throws an error the port throws before it returns a promise to the caller", () => {
      const port = () => {
        throw error;
      };

      const process = Scheduler.spawn(
        buildCaller(buildEntry(port, 0), buildCatcher()),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);
    });

    it("lets two processes wait at once", async () => {
      const deferreds = [buildDeferred(), buildDeferred()];
      const entry = buildEntry((index) => deferreds[index].promise, 1);

      const first = spawnWaiting(entry, [0]);
      const second = spawnWaiting(entry, [1]);

      deferreds[1].resolve(b);
      await nextMacrotask();

      assert.strictEqual(first.status, "waiting");
      assert.strictEqual(second.result, b);

      deferreds[0].resolve(a);
      await nextMacrotask();

      assert.strictEqual(first.result, a);
    });

    it("throws in the root process before it calls the port", () => {
      const port = sinon.spy();

      assertCantWait(
        () => Scheduler.callEntry(buildEntry(port, 0), []),
        "wait for :my_module.my_port/0",
      );

      sinon.assert.notCalled(port);
    });

    it("throws in a call from JS before it calls the port", () => {
      const port = sinon.spy();

      const process = Scheduler.spawn((stack) => {
        assertCantWait(
          () => Scheduler.callEntry(buildEntry(port, 0), []),
          "wait for :my_module.my_port/0",
        );

        return stack.pop();
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      sinon.assert.notCalled(port);
    });
  });

  describe("processCount()", () => {
    it("counts the root process and the standard output devices", () => {
      const deviceCount = StandardDevices.registeredNames().length;

      assert.strictEqual(Scheduler.processCount(), deviceCount + 1);

      // The root process and the devices are made by now.
      Scheduler.current();
      Scheduler.registeredNames();
      assert.strictEqual(Scheduler.processCount(), deviceCount + 1);
    });

    it("counts the spawned processes until they end", () => {
      const count = Scheduler.processCount();
      const waitingProcess = Scheduler.spawn(pauser, []);
      Scheduler.spawn(identity, []);
      assert.strictEqual(Scheduler.processCount(), count + 2);

      Scheduler.run();
      assert.strictEqual(Scheduler.processCount(), count + 1);

      Scheduler.resume(waitingProcess);
      Scheduler.run();
      assert.strictEqual(Scheduler.processCount(), count);
    });
  });

  describe("processes()", () => {
    it("gives the root process, the standard output devices and the live spawned processes", () => {
      const waitingProcess = Scheduler.spawn(pauser, []);
      Scheduler.spawn(identity, []);
      Scheduler.run();

      assert.deepStrictEqual(
        Scheduler.processes().map((process) => process.pid),
        [
          ERTS.INIT_PID,
          StandardDevices.userPid,
          StandardDevices.standardErrorPid,
          waitingProcess.pid,
        ],
      );
    });
  });

  describe("processes", () => {
    it("gives spawned processes PIDs made from a counter that starts at 3", () => {
      const process1 = Scheduler.spawn(identity, []);
      const process2 = Scheduler.spawn(identity, []);

      assert.deepStrictEqual(process1.pid, clientPid(3));
      assert.strictEqual(process1.id, 3);
      assert.deepStrictEqual(process2.pid, clientPid(4));
      assert.strictEqual(process2.id, 4);
    });

    it("gives no spawned process the PID of a standard output device", () => {
      for (let i = 0; i < 3; ++i) {
        const process = Scheduler.spawn(identity, []);
        assert.isFalse(StandardDevices.isDevice(process.pid));
      }
    });

    it("gives spawned processes PIDs with this page load's creation", () => {
      const process = Scheduler.spawn(identity, []);

      assert.strictEqual(process.pid.node, NodeTable.CLIENT_NODE);
      assert.strictEqual(process.pid.segments[2], NodeTable.clientCreation);
    });

    it("gives spawned processes the process flags the system flags changed before", () => {
      const older = Scheduler.spawn(identity, []);
      ERTS.systemFlags.setProcessDefault("fullsweep_after", Type.integer(1));
      const newer = Scheduler.spawn(identity, []);
      ERTS.systemFlags.setProcessDefault("fullsweep_after", Type.integer(2));

      assert.isNull(older.flags);
      assert.isNull(Scheduler.current().flags);

      assert.deepStrictEqual(
        newer.flags,
        new Map([["fullsweep_after", Type.integer(1)]]),
      );
    });

    it("reset() drops the system flags' state that belongs to processes", () => {
      const {pid} = Scheduler.current();
      ERTS.systemFlags.hold("block", pid);
      ERTS.systemFlags.sequentialTracer = pid;

      Scheduler.reset();

      assert.isFalse(ERTS.systemFlags.isHeld("block"));
      assert.isNull(ERTS.systemFlags.sequentialTracer);
    });

    it("reset() leaves the other system flags", () => {
      ERTS.systemFlags.setProcessDefault("fullsweep_after", Type.integer(1));

      Scheduler.reset();

      assert.deepStrictEqual(
        ERTS.systemFlags.processDefault("fullsweep_after"),
        Type.integer(1),
      );
    });

    it("current() is the running process inside a block", () => {
      let seen = null;

      function inspector() {
        seen = Scheduler.current();
        return state.stack.pop();
      }

      const process = Scheduler.spawn(inspector, []);

      Scheduler.run();

      assert.strictEqual(seen, process);
      assert.strictEqual(Scheduler.current().pid, ERTS.INIT_PID);
    });

    it("current() is the root process outside the loop", () => {
      const root = Scheduler.current();

      assert.strictEqual(root.pid, ERTS.INIT_PID);
      assert.strictEqual(root.id, 0);
      assert.deepStrictEqual(root.mailbox.toArray(), []);
      assert.deepStrictEqual(root.stack, []);
      assert.isNull(root.next);
      assert.isNull(root.frames);
      assert.strictEqual(Scheduler.current(), root);
    });

    it("isSpawnedProcessRunning() is true inside a block, also in a call from JS", () => {
      const seen = [];

      function inspector() {
        seen.push(Scheduler.isSpawnedProcessRunning());
        return state.stack.pop();
      }

      function caller(stack) {
        Scheduler.callEntry(inspector, []);
        seen.push(Scheduler.isSpawnedProcessRunning());
        return stack.pop();
      }

      Scheduler.spawn(caller, []);
      Scheduler.run();

      assert.deepStrictEqual(seen, [true, true]);
    });

    it("isSpawnedProcessRunning() is false outside the loop, also in a call from JS", () => {
      let seen = null;

      function inspector() {
        seen = Scheduler.isSpawnedProcessRunning();
        return state.stack.pop();
      }

      Scheduler.spawn(identity, []);

      assert.isFalse(Scheduler.isSpawnedProcessRunning());

      Scheduler.callEntry(inspector, []);
      assert.isFalse(seen);

      Scheduler.run();
      assert.isFalse(Scheduler.isSpawnedProcessRunning());
    });

    it("isSpawnedProcessRunning() is false in a process made by start(), also after it paused", async () => {
      const seen = [];

      const promise = Scheduler.start(
        pausable((stack) => {
          seen.push(Scheduler.isSpawnedProcessRunning());
          stack.push(() => {
            seen.push(Scheduler.isSpawnedProcessRunning());
            return stack.pop();
          });

          return Scheduler.awaitPromise(Promise.resolve(1), stack.pop());
        }),
        [],
      );

      await promise;

      assert.deepStrictEqual(seen, [false, false]);
    });

    it("lookup() finds a live spawned process", () => {
      Scheduler.spawn(identity, []);
      const process = Scheduler.spawn(identity, []);

      assert.strictEqual(Scheduler.lookup(clientPid(4)), process);
    });

    it("lookup() finds the root process", () => {
      assert.strictEqual(Scheduler.lookup(clientPid(0)), Scheduler.current());
    });

    it("lookup() gives null for a PID no process has had", () => {
      assert.isNull(Scheduler.lookup(clientPid(3)));
    });

    it("lookup() gives null for a PID of another node", () => {
      Scheduler.spawn(identity, []);

      assert.isNull(Scheduler.lookup(Type.pid("my_node@my_host", [3, 0, 0])));
    });

    it("lookup() gives null for a PID of another creation", () => {
      Scheduler.spawn(identity, []);

      assert.isNull(
        Scheduler.lookup(Type.pid(NodeTable.CLIENT_NODE, [3, 0, 1])),
      );
    });

    describe("a PID saved by an earlier page load", () => {
      const clientCreation = NodeTable.clientCreation;

      afterEach(() => {
        NodeTable.clientCreation = clientCreation;
        Scheduler.reset();
      });

      // Plays the next page load, and returns the PID read back in it.
      function restoreInNextPageLoad(pid) {
        const serialized = Serializer.serialize(pid, "client");

        Scheduler.reset();
        NodeTable.clientCreation = (clientCreation ^ 1) >>> 0;

        return Deserializer.deserialize(serialized);
      }

      it("isn't the PID of the process that has its number now", () => {
        const oldPid = restoreInNextPageLoad(Scheduler.spawn(pauser, []).pid);
        const process = Scheduler.spawn(pauser, []);

        assert.strictEqual(oldPid.segments[0], process.pid.segments[0]);
        assert.isFalse(Interpreter.isStrictlyEqual(oldPid, process.pid));
        assert.isNull(Scheduler.lookup(oldPid));
        assert.strictEqual(Scheduler.lookup(process.pid), process);
      });

      it("isn't the PID of the root process", () => {
        const oldPid = restoreInNextPageLoad(ERTS.INIT_PID);

        assert.isFalse(Interpreter.isStrictlyEqual(oldPid, ERTS.INIT_PID));
        assert.isNull(Scheduler.lookup(oldPid));

        assert.strictEqual(
          Scheduler.lookup(ERTS.INIT_PID),
          Scheduler.current(),
        );
      });
    });

    it("lookup() gives null for a PID with the id of a live process but another serial", () => {
      Scheduler.spawn(identity, []);

      assert.isNull(Scheduler.lookup(clientPid(3, 1)));
    });

    it("lookup() gives null for a PID whose id is past 28 bits", () => {
      assert.isNull(Scheduler.lookup(clientPid(2 ** 28)));
    });

    it("spawn() in a web worker puts the worker's slot in the PID, as spawner and home", () => {
      ERTS.threads = Threads;
      Threads.ownSlot = 2;

      try {
        const process1 = Scheduler.spawn(identity, []);
        const process2 = Scheduler.spawn(identity, []);

        assert.deepStrictEqual(process1.pid, clientPid(3, 0x202));
        assert.deepStrictEqual(process2.pid, clientPid(4, 0x202));
        assert.strictEqual(ProcessNumber.homeSlot(process1.id), 2);
        assert.strictEqual(ProcessNumber.spawnerSlot(process1.id), 2);
      } finally {
        ERTS.threads = null;
        Threads.reset();
      }
    });

    it("lookup() finds a web worker's process by the PID list_to_pid/1 reads back", () => {
      ERTS.threads = Threads;
      Threads.ownSlot = 2;

      try {
        const process = Scheduler.spawn(identity, []);
        const text = Erlang["pid_to_list/1"](process.pid);
        const pid = Erlang["list_to_pid/1"](text);

        assert.deepStrictEqual(pid, process.pid);
        assert.strictEqual(Scheduler.lookup(pid), process);
      } finally {
        ERTS.threads = null;
        Threads.reset();
      }
    });

    it("isLocalPid() accepts the PIDs of this client, also when no process has had them", () => {
      assert.isTrue(Scheduler.isLocalPid(ERTS.INIT_PID));
      assert.isTrue(Scheduler.isLocalPid(clientPid(99, 3)));
    });

    it("isLocalPid() rejects a PID of another node", () => {
      const pid = Type.pid("my_node@my_host", [1, 0, 0]);

      assert.isFalse(Scheduler.isLocalPid(pid));
    });

    it("isLocalPid() rejects a PID of another creation", () => {
      const pid = Type.pid(NodeTable.CLIENT_NODE, [1, 0, 1]);

      assert.isFalse(Scheduler.isLocalPid(pid));
    });

    it("keeps a waiting process in the table", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.run();

      assert.strictEqual(Scheduler.lookup(process.pid), process);
    });

    it("pidFor() carries an id past 28 bits into the serial", () => {
      assert.deepStrictEqual(
        Scheduler.pidFor(2 ** 28 - 1),
        clientPid(2 ** 28 - 1, 0),
      );
      assert.deepStrictEqual(Scheduler.pidFor(2 ** 28), clientPid(0, 1));
      assert.deepStrictEqual(
        Scheduler.pidFor(2 ** 28 * 3 + 5),
        clientPid(5, 3),
      );
    });
  });

  describe("in a web worker", () => {
    const deviceNames = [Type.atom("standard_error"), Type.atom("user")];

    beforeEach(() => {
      ERTS.threads = Threads;
      Threads.ownSlot = 2;
    });

    afterEach(() => {
      Scheduler.reset();
      Threads.reset();
      ERTS.threads = null;
    });

    it("the root process has a PID of its own, made from the worker's slot", () => {
      const root = Scheduler.rootProcess();

      assert.strictEqual(root.id, ProcessNumber.ofRoot(2));
      assert.deepStrictEqual(root.pid, clientPid(0, 0x202));
      assert.strictEqual(Scheduler.current(), root);
    });

    it("lookup() finds the worker's root process, but not the page's or the devices", () => {
      const root = Scheduler.rootProcess();
      const pids = [root.pid, clientPid(0), clientPid(1), clientPid(2)];
      const findAll = () => pids.map((pid) => Scheduler.lookup(pid));
      let found;

      Scheduler.spawn(() => {
        found = findAll();
        return state.stack.pop();
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(found, [root, null, null, null]);
      assert.deepStrictEqual(findAll(), [root, null, null, null]);
    });

    it("an exit signal that the root process ignores is logged with its PID", () => {
      const root = Scheduler.rootProcess();

      Scheduler.spawn(() => {
        Scheduler.exitSignal(
          state.process.pid,
          root,
          Type.atom("my_reason"),
          "exit",
        );

        return state.stack.pop();
      }, []);

      Scheduler.run();

      sinon.assert.calledOnceWithExactly(
        consoleErrorStub,
        "Process #PID<0.0.514> can't end, so it ignored an exit signal from #PID<0.3.514>\n** (exit) :my_reason",
      );
    });

    it("lookup() doesn't find the root process of another worker", () => {
      assert.isNull(Scheduler.lookup(clientPid(0, 0x303)));
    });

    it("whereis() gives the PIDs of the page's devices, and lookupName() doesn't", () => {
      assert.strictEqual(
        Scheduler.whereis(Type.atom("user")),
        StandardDevices.userPid,
      );

      assert.strictEqual(
        Scheduler.whereis(Type.atom("standard_error")),
        StandardDevices.standardErrorPid,
      );

      assert.isNull(Scheduler.whereis(Type.atom("my_name")));
      assert.isNull(Scheduler.lookupName(Type.atom("user")));
    });

    it("registeredNames() has the devices and the worker's own names", () => {
      const name = Type.atom("my_name");
      Scheduler.register(name, Scheduler.spawn(pauser, []));

      assert.deepStrictEqual(Scheduler.registeredNames(), [
        ...deviceNames,
        name,
      ]);
    });

    it("starts no server on demand", () => {
      const name = Type.atom("elixir_config");
      const spawn = sinon.spy(Scheduler, "spawn");

      assert.isNull(Scheduler.lookupName(name));
      assert.isNull(Scheduler.whereis(name));
      assert.isFalse(Scheduler.sendToName(name, Type.atom("my_message")));

      sinon.assert.notCalled(spawn);
    });
  });

  describe("ended processes", () => {
    beforeEach(() => {
      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;
    });

    const nocatch = (value) => Type.tuple([Type.atom("nocatch"), value]);

    // The report's stacktrace and the boxed one of an error raised under buildFrame("my_fun").
    const stacktraceText = "    MyModule.my_fun/0\n";

    const boxedStacktrace = Type.list([
      Type.tuple([
        Type.alias("MyModule"),
        Type.atom("my_fun"),
        Type.integer(0),
        Type.list(),
      ]),
    ]);

    // Runs a process that fails with the error made by build, with a call stack frame or without.
    function failWith(build, {framed = false} = {}) {
      const process = Scheduler.spawn(() => {
        if (framed) {
          CallStack.push(buildFrame("my_fun"));
        }

        throw build();
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "failed");

      return process;
    }

    function boxedError(value, kind = "error") {
      return () => new HologramBoxedError(value, Type.atom(kind));
    }

    // An error the way compiled code raises it, with the frame that raised it in its stacktrace also
    // when there is no call stack.
    function raisedError() {
      try {
        Erlang["error/1"](Type.errorStruct("MyError", "my message"));
      } catch (error) {
        return error;
      }
    }

    function revokedProxy() {
      const {proxy, revoke} = Proxy.revocable({}, {});
      revoke();

      return proxy;
    }

    function assertNothingLeft(process) {
      assert.isNull(Scheduler.lookup(process.pid));
      assert.isNull(process.aliases);
      assert.isNull(process.dictionary);
      assert.isNull(process.flags);
      assert.isNull(process.frames);
      assert.isNull(process.mailbox);
      assert.isNull(process.monitoredBy);
      assert.isNull(process.monitors);
      assert.isNull(process.next);
      assert.isNull(process.receiveTimer);
      assert.isNull(process.stack);
      assert.isNull(process.timeoutNext);
      assert.isNull(process.timers);
      assert.isFalse(process.waitingForMessage);
      assert.isNull(process.x);
    }

    describe("exitReason", () => {
      it("is null while the process lives", () => {
        const process = Scheduler.spawn(pauser, []);
        assert.isNull(process.exitReason);

        Scheduler.run();
        assert.isNull(process.exitReason);
      });

      it("is normal for a process that returned", () => {
        const process = Scheduler.spawn(identity, [Type.integer(1)]);

        Scheduler.run();

        assert.deepStrictEqual(process.exitReason, Type.atom("normal"));
      });

      it("is the reason of an exit", () => {
        const reason = Type.atom("my_reason");
        const process = failWith(boxedError(reason, "exit"), {framed: true});

        assert.strictEqual(process.exitReason, reason);
      });

      it("is the raw reason and the stacktrace for an error", () => {
        const process = failWith(boxedError(Type.atom("badarg")), {
          framed: true,
        });

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([Type.atom("badarg"), boxedStacktrace]),
        );
      });

      it("is the exception struct and the stacktrace for a raise", () => {
        const struct = Type.errorStruct("MyError", "my message");
        const process = failWith(boxedError(struct), {framed: true});

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([struct, boxedStacktrace]),
        );
      });

      it("is nocatch with the value and the stacktrace for a throw", () => {
        const process = failWith(boxedError(Type.atom("t"), "throw"), {
          framed: true,
        });

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([nocatch(Type.atom("t")), boxedStacktrace]),
        );
      });

      it("has an empty stacktrace for an error without frames", () => {
        const process = failWith(boxedError(Type.atom("badarg")));

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([Type.atom("badarg"), Type.list()]),
        );
      });

      it("keeps a stacktrace that is already boxed", () => {
        const process = failWith(() => {
          const error = new HologramBoxedError(Type.atom("badarg"));
          error.stacktrace = boxedStacktrace;

          return error;
        });

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([Type.atom("badarg"), boxedStacktrace]),
        );
      });

      it("is the Hologram.JSError struct and the stacktrace for an error of the app's JS", () => {
        const error = JsError.wrap(new TypeError("my error"));

        const process = failWith(
          () => {
            error.stacktrace = CallStack.snapshot();
            return error;
          },
          {framed: true},
        );

        assert.deepStrictEqual(
          process.exitReason,
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          Type.tuple([error.value, boxedStacktrace]),
        );
      });

      it("is js_error with the message for a JS error", () => {
        const process = failWith(() => new TypeError("my error"), {
          framed: true,
        });

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([
            Type.tuple([Type.atom("js_error"), Type.bitstring("my error")]),
            Type.list(),
          ]),
        );
      });

      it("is js_error with the value as text for a thrown JS value that isn't an error", () => {
        const process = failWith(() => "my value");

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([
            Type.tuple([Type.atom("js_error"), Type.bitstring("my value")]),
            Type.list(),
          ]),
        );
      });

      it("is js_error with a fixed text for a thrown JS value that can't be turned into a string", () => {
        const process = failWith(() => Object.create(null));

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([
            Type.tuple([
              Type.atom("js_error"),
              Type.bitstring("unprintable JavaScript value"),
            ]),
            Type.list(),
          ]),
        );
      });

      it("is js_error for a boxed error that can't be read, and the loop goes on", () => {
        const error = new HologramBoxedError(Type.atom("badarg"));

        Object.defineProperty(error, "message", {value: "my message"});

        Object.defineProperty(error, "value", {
          get() {
            throw new Error("boom");
          },
        });

        const process1 = Scheduler.spawn(buildThrower(error), []);
        const process2 = Scheduler.spawn(identity, [2]);

        Scheduler.run();

        assert.deepStrictEqual(
          process1.exitReason,
          Type.tuple([
            Type.tuple([Type.atom("js_error"), Type.bitstring("my message")]),
            Type.list(),
          ]),
        );

        assertNothingLeft(process1);
        assert.strictEqual(process2.status, "done");
      });

      it("is js_error for a proxy around a boxed error", () => {
        const process = failWith(
          () =>
            new Proxy(new HologramBoxedError(Type.atom("badarg")), {
              get(target, key) {
                return key === "message" ? "my message" : target[key];
              },
            }),
        );

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([
            Type.tuple([Type.atom("js_error"), Type.bitstring("my message")]),
            Type.list(),
          ]),
        );
      });

      it("is js_error for a ProcessExit whose reason can't be read, and the loop goes on", () => {
        const error = new ProcessExit(Type.atom("boom"));

        Object.defineProperty(error, "message", {value: "my message"});

        Object.defineProperty(error, "reason", {
          get() {
            throw new Error("boom");
          },
        });

        const process1 = Scheduler.spawn(buildThrower(error), []);
        const process2 = Scheduler.spawn(identity, [2]);

        Scheduler.run();

        assert.deepStrictEqual(
          process1.exitReason,
          Type.tuple([
            Type.tuple([Type.atom("js_error"), Type.bitstring("my message")]),
            Type.list(),
          ]),
        );

        assert.strictEqual(process1.status, "failed");
        assertNothingLeft(process1);
        assert.strictEqual(process2.status, "done");
      });

      it("is js_error for a proxy around a ProcessExit, and the loop goes on", () => {
        const error = new Proxy(new ProcessExit(Type.atom("boom")), {
          get(target, key) {
            return key === "message" ? "my message" : target[key];
          },
        });

        const process1 = Scheduler.spawn(buildThrower(error), []);
        const process2 = Scheduler.spawn(identity, [2]);

        Scheduler.run();

        assert.deepStrictEqual(
          process1.exitReason,
          Type.tuple([
            Type.tuple([Type.atom("js_error"), Type.bitstring("my message")]),
            Type.list(),
          ]),
        );

        assert.strictEqual(process1.status, "failed");
        assertNothingLeft(process1);
        assert.strictEqual(process2.status, "done");
      });

      it("has an empty stacktrace for an already boxed one with client stacktraces off", () => {
        globalThis.Hologram.config.stacktraces = false;

        const process = failWith(() => {
          const error = new HologramBoxedError(Type.atom("badarg"));
          error.stacktrace = boxedStacktrace;

          return error;
        });

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([Type.atom("badarg"), Type.list()]),
        );
      });

      it("has an empty stacktrace for a raised error with client stacktraces off", () => {
        globalThis.Hologram.config.stacktraces = false;
        const process = failWith(raisedError);

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([Type.errorStruct("MyError", "my message"), Type.list()]),
        );
      });
    });

    describe("crash report", () => {
      it("gives the report of a Hologram.JSError, and the JS error it was made from", () => {
        const original = new TypeError("bad %s width");
        failWith(() => JsError.wrap(original), {framed: true});

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          `Process #PID<0.3.0> raised an exception\n** (Hologram.JSError) bad %s width\n${stacktraceText}`,
          original,
        );
      });

      it("gives the report alone for a Hologram.JSError made from a value that isn't an object", () => {
        failWith(() => JsError.wrap("my value"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.3.0> raised an exception\n** (Hologram.JSError) my value",
        );
      });

      it("gives the banner and the stacktrace of an error", () => {
        failWith(boxedError(Type.errorStruct("MyError", "my message")), {
          framed: true,
        });

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          `Process #PID<0.3.0> raised an exception\n** (MyError) my message\n${stacktraceText}`,
        );
      });

      it("gives the banner alone for an error without a stacktrace", () => {
        failWith(boxedError(Type.errorStruct("MyError", "my message")));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.3.0> raised an exception\n** (MyError) my message",
        );
      });

      it("gives the banner alone for a raised error with client stacktraces off", () => {
        globalThis.Hologram.config.stacktraces = false;
        failWith(raisedError);

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.3.0> raised an exception\n** (MyError) my message",
        );
      });

      it("gives the text worked out from the stacktrace of the error", () => {
        const normalizeError = sinon.spy(Interpreter, "normalizeError");
        failWith(boxedError(Type.atom("undef")), {framed: true});

        sinon.assert.calledOnce(consoleErrorStub);

        sinon.assert.alwaysCalledWithExactly(
          normalizeError,
          Type.atom("undef"),
          boxedStacktrace,
          null,
        );
      });

      it("gives the hint of an undef without a stacktrace", () => {
        const normalizeError = sinon.spy(Interpreter, "normalizeError");

        failWith(() => {
          const error = new HologramBoxedError(Type.atom("undef"));
          error.hint = "my hint";

          return error;
        });

        sinon.assert.calledOnce(consoleErrorStub);

        assert.deepStrictEqual(normalizeError.lastCall.args, [
          Type.atom("undef"),
          Type.list(),
          "my hint",
        ]);
      });

      it("gives a throw as a nocatch error with the stacktrace of the throw", () => {
        failWith(boxedError(Type.atom("t"), "throw"), {framed: true});

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          `Process #PID<0.3.0> raised an exception\n** (ErlangError) Erlang error: {:nocatch, :t}\n${stacktraceText}`,
        );
      });

      it("gives the banner alone for a throw without a stacktrace", () => {
        // A frame outside the process mustn't show in its report.
        CallStack.push(buildFrame("outside"));
        failWith(boxedError(Type.atom("t"), "throw"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.3.0> raised an exception\n** (ErlangError) Erlang error: {:nocatch, :t}",
        );
      });

      it("gives the name and the message of a JS error, and the error itself", () => {
        const process = failWith(() => new TypeError("my error"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.3.0> raised an exception\n** (TypeError) my error",
          process.error,
        );
      });

      it("gives the message of a JS error as it is when it has a format specifier", () => {
        const process = failWith(() => new Error("bad %s width"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.3.0> raised an exception\n** (Error) bad %s width",
          process.error,
        );
      });

      it("gives a thrown JS value that isn't an error", () => {
        failWith(() => "my value");

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.3.0> raised an exception\n** (throw) my value",
          "my value",
        );
      });

      it("gives a proxy around a boxed error like any other thrown JS value", () => {
        const process = failWith(
          () => new Proxy(new HologramBoxedError(Type.atom("badarg")), {}),
        );

        sinon.assert.calledOnce(consoleErrorStub);

        const args = consoleErrorStub.firstCall.args;
        assert.strictEqual(args[0], "%s");

        assert.strictEqual(
          args[1],
          "Process #PID<0.3.0> raised an exception\n** (throw) unprintable JavaScript value",
        );

        assert.strictEqual(args[2], process.error);
      });

      it("gives a fixed text for a thrown JS value that can't be turned into a string", () => {
        const value = Object.create(null);
        failWith(() => value);

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.3.0> raised an exception\n** (throw) unprintable JavaScript value",
          value,
        );
      });

      it("is logged for a thrown JS value whose class can't be checked, and the loop goes on", () => {
        const process1 = Scheduler.spawn(buildThrower(revokedProxy()), []);
        const process2 = Scheduler.spawn(identity, [2]);

        Scheduler.run();

        assert.strictEqual(process1.status, "failed");
        assert.strictEqual(process2.status, "done");
        sinon.assert.calledOnce(consoleErrorStub);

        assert.strictEqual(
          consoleErrorStub.firstCall.args[1],
          "Process #PID<0.3.0> raised an exception\n** (throw) unprintable JavaScript value",
        );
      });

      it("gives the banner alone when formatting the stacktrace fails, and the loop goes on", () => {
        sinon.stub(Interpreter, "formatBoxedError").throws(new Error("boom"));

        const process1 = Scheduler.spawn(
          buildThrower(
            new HologramBoxedError(Type.atom("t"), Type.atom("throw")),
          ),
          [],
        );

        const process2 = Scheduler.spawn(identity, [2]);

        Scheduler.run();

        assert.strictEqual(process1.status, "failed");
        assert.strictEqual(process2.status, "done");

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.3.0> raised an exception\n** (ErlangError) Erlang error: {:nocatch, :t}",
        );
      });

      it("is dropped when console.error throws, and the loop goes on", () => {
        consoleErrorStub.throws(new Error("boom"));

        const process1 = Scheduler.spawn(
          buildThrower(new Error("my error")),
          [],
        );

        const process2 = Scheduler.spawn(identity, [2]);

        Scheduler.run();

        assert.strictEqual(process1.status, "failed");
        assert.strictEqual(process2.status, "done");
        sinon.assert.calledOnce(consoleErrorStub);
      });

      it("isn't logged for an exit", () => {
        failWith(boxedError(Type.atom("my_reason"), "exit"), {framed: true});

        sinon.assert.notCalled(consoleErrorStub);
      });

      it("isn't logged for a process that returned", () => {
        Scheduler.spawn(identity, []);
        Scheduler.run();

        sinon.assert.notCalled(consoleErrorStub);
      });
    });

    describe("cleanup", () => {
      it("leaves nothing of a process that returned", () => {
        const process = Scheduler.spawn(identity, []);

        Scheduler.run();

        assertNothingLeft(process);
      });

      it("leaves nothing of a process that failed", () => {
        assertNothingLeft(failWith(() => new Error("my error")));
      });

      it("leaves nothing of a process whose crash report can't be logged", () => {
        consoleErrorStub.throws(new Error("boom"));

        const process = Scheduler.spawn(
          buildThrower(new Error("my error")),
          [],
        );

        Scheduler.run();

        assertNothingLeft(process);
      });

      it("leaves nothing of a process that failed after it started to wait for a message", () => {
        const process = Scheduler.spawn(() => {
          Scheduler.waitForMessage(identity, 1_000, identity);
          throw new Error("my error");
        }, []);

        Scheduler.run();

        assertNothingLeft(process);
      });

      it("leaves nothing of a process that failed after it resumed itself", () => {
        const process = Scheduler.spawn(() => {
          Scheduler.pause(identity);
          Scheduler.resume(state.process, [1]);
          throw new Error("my error");
        }, []);

        Scheduler.run();

        assertNothingLeft(process);
      });
    });
  });

  describe("links and exit signals", () => {
    const kill = Type.atom("kill");
    const killed = Type.atom("killed");
    const normal = Type.atom("normal");
    const reason = Type.atom("my_reason");

    const exitMessage = (process, reason) =>
      Type.tuple([Type.atom("EXIT"), process.pid, reason]);

    // Sends an exit signal from the current process, like exit/2 does.
    function exit(process, reason) {
      Scheduler.exitSignal(Scheduler.current().pid, process, reason, "exit");
    }

    // Returns a block that exits with the reason, like exit/1.
    function exiter(reason) {
      return buildThrower(new HologramBoxedError(reason, Type.atom("exit")));
    }

    function linkKeys(process) {
      return [...process.links.keys()];
    }

    // Starts a process that waits for a message that never comes.
    function spawnWaiter() {
      const process = Scheduler.spawn(
        receiver(() => false),
        [],
      );

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      return process;
    }

    function spawnTrappingWaiter() {
      const process = spawnWaiter();
      process.trapExit = true;

      return process;
    }

    // Runs fun as the code of a new process, which returns :returned.
    function runInProcess(fun) {
      const process = Scheduler.spawn(() => {
        state.process.flags = new Map([["priority", Type.atom("high")]]);
        fun(state.process);
        x[0] = Type.atom("returned");
        return state.stack.pop();
      }, []);

      Scheduler.run();

      return process;
    }

    // The ProcessExit fun throws.
    function processExitOf(fun) {
      try {
        fun();
      } catch (error) {
        assert.instanceOf(error, ProcessExit);
        return error;
      }

      assert.fail("no ProcessExit was thrown");
    }

    function assertExited(process, expectedReason) {
      assert.strictEqual(process.status, "exited");
      assert.deepStrictEqual(process.exitReason, expectedReason);
      assert.isNull(process.error);
      assert.isNull(process.result);

      assert.isNull(Scheduler.lookup(process.pid));
      assert.isNull(process.aliases);
      assert.isNull(process.dictionary);
      assert.isNull(process.flags);
      assert.isNull(process.frames);
      assert.isNull(process.links);
      assert.isNull(process.mailbox);
      assert.isNull(process.monitoredBy);
      assert.isNull(process.monitors);
      assert.isNull(process.next);
      assert.isNull(process.receiveTimer);
      assert.isNull(process.stack);
      assert.isNull(process.timeoutNext);
      assert.isNull(process.timers);
      assert.isFalse(process.waitingForMessage);
      assert.isNull(process.x);
    }

    function assertReturned(process) {
      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.atom("returned"));
    }

    describe("link() and unlink()", () => {
      it("link() puts the link on both ends", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();

        Scheduler.link(process1, process2);

        assert.deepStrictEqual(
          [...process1.links],
          [
            [
              Type.encodeMapKey(process2.pid),
              {
                pid: process2.pid,
                priority: false,
                unlinkId: null,
                relinkedId: null,
              },
            ],
          ],
        );

        assert.deepStrictEqual(
          [...process2.links],
          [
            [
              Type.encodeMapKey(process1.pid),
              {
                pid: process1.pid,
                priority: false,
                unlinkId: null,
                relinkedId: null,
              },
            ],
          ],
        );
      });

      it("link() sets the priority option of the first process's side, anew on each call", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();

        const assertPriorities = (priority1, priority2) => {
          const [link1] = process1.links.values();
          const [link2] = process2.links.values();

          assert.deepStrictEqual(link1, {
            pid: process2.pid,
            priority: priority1,
            unlinkId: null,
            relinkedId: null,
          });

          assert.deepStrictEqual(link2, {
            pid: process1.pid,
            priority: priority2,
            unlinkId: null,
            relinkedId: null,
          });
        };

        Scheduler.link(process1, process2, true);
        assertPriorities(true, false);

        Scheduler.link(process2, process1);
        assertPriorities(true, false);

        Scheduler.link(process2, process1, true);
        assertPriorities(true, true);

        Scheduler.link(process1, process2);
        assertPriorities(false, true);
      });

      it("link() links processes once", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();

        Scheduler.link(process1, process2);
        Scheduler.link(process2, process1);

        assert.strictEqual(process1.links.size, 1);
        assert.strictEqual(process2.links.size, 1);
      });

      it("link() doesn't link a process to itself", () => {
        const process = spawnWaiter();

        Scheduler.link(process, process);

        assert.isNull(process.links);
      });

      it("link() throws for a process that ended, and links nothing", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        exit(process2, reason);

        for (const [first, second] of [
          [process1, process2],
          [process2, process1],
        ]) {
          assert.throw(
            () => Scheduler.link(first, second),
            HologramInterpreterError,
            "can't link a process that has ended",
          );
        }

        assert.isNull(process1.links);
        assert.isNull(process2.links);
      });

      it("unlink() takes the link from both ends, and no signal goes through it anymore", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        const process3 = spawnWaiter();
        Scheduler.link(process1, process2);
        Scheduler.link(process1, process3);

        Scheduler.unlink(process2, process1);

        assert.deepStrictEqual(linkKeys(process1), [
          Type.encodeMapKey(process3.pid),
        ]);
        assert.strictEqual(process2.links.size, 0);

        exit(process1, reason);

        assert.strictEqual(process2.status, "waiting");
        assertExited(process3, reason);
      });

      it("unlink() does nothing for processes that aren't linked", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();

        Scheduler.unlink(process1, process2);

        assert.isNull(process1.links);
        assert.isNull(process2.links);
      });
    });

    describe("through a link with the priority option", () => {
      const ordinary = Type.atom("ordinary");

      it("put the EXIT message ahead only for the side that has the option", () => {
        const ending = spawnWaiter();
        const withOption = spawnTrappingWaiter();
        const withoutOption = spawnTrappingWaiter();

        Scheduler.link(withOption, ending, true);
        Scheduler.link(ending, withoutOption, true);

        for (const process of [withOption, withoutOption]) {
          Scheduler.send(process.pid, ordinary);
        }

        exit(ending, reason);

        const message = exitMessage(ending, reason);

        assert.deepStrictEqual(withOption.mailbox.toArray(), [
          message,
          ordinary,
        ]);
        assert.deepStrictEqual(withoutOption.mailbox.toArray(), [
          ordinary,
          message,
        ]);
      });

      it("put the EXIT message ahead when an exit signal goes through a chain of links", () => {
        const first = spawnWaiter();
        const second = spawnWaiter();
        const last = spawnTrappingWaiter();

        Scheduler.link(first, second);
        Scheduler.link(last, second, true);
        Scheduler.send(last.pid, ordinary);

        exit(first, reason);

        assert.deepStrictEqual(last.mailbox.toArray(), [
          exitMessage(second, reason),
          ordinary,
        ]);
      });

      it("don't go ahead when they are sent with exitSignal() to a linked process", () => {
        const process = spawnTrappingWaiter();
        const current = Scheduler.current();

        Scheduler.link(process, current, true);
        Scheduler.send(process.pid, ordinary);
        exit(process, reason);

        assert.deepStrictEqual(process.mailbox.toArray(), [
          ordinary,
          exitMessage(current, reason),
        ]);
      });
    });

    describe("from a process that ends by itself", () => {
      // Starts a process with the entry, links it to the given one and runs it.
      function runLinked(entry, linked) {
        const process = Scheduler.spawn(entry, []);
        Scheduler.link(process, linked);
        Scheduler.run();

        return process;
      }

      it("a normal end leaves a linked process alive, without the link", () => {
        const linked = spawnWaiter();

        const process = runLinked(identity, linked);

        assert.strictEqual(process.status, "done");
        assert.isNull(process.links);
        assert.strictEqual(linked.status, "waiting");
        assert.strictEqual(linked.links.size, 0);
        assert.deepStrictEqual(linked.mailbox.toArray(), []);
      });

      it("a normal end sends a message to a linked process that traps exits", () => {
        const linked = spawnTrappingWaiter();

        const process = runLinked(identity, linked);

        assert.deepStrictEqual(linked.mailbox.toArray(), [
          exitMessage(process, normal),
        ]);
        assert.strictEqual(linked.links.size, 0);
      });

      it("an abnormal end ends a linked process with the same reason", () => {
        const linked = spawnWaiter();

        const process = runLinked(exiter(reason), linked);

        assert.strictEqual(process.status, "failed");
        assert.isNull(process.links);
        assertExited(linked, reason);
      });

      it("an abnormal end sends a message to a linked process that traps exits", () => {
        const linked = spawnTrappingWaiter();

        const process = runLinked(exiter(reason), linked);

        assert.strictEqual(linked.status, "waiting");
        assert.deepStrictEqual(linked.mailbox.toArray(), [
          exitMessage(process, reason),
        ]);
      });

      it("an error ends a linked process with the reason and the stacktrace, and is reported once", () => {
        const linked = spawnWaiter();

        runLinked(buildThrower(new HologramBoxedError(reason)), linked);

        assertExited(linked, Type.tuple([reason, Type.list()]));
        sinon.assert.calledOnce(consoleErrorStub);
      });

      it("kill through a link ends the linked process with kill", () => {
        const linked = spawnWaiter();

        runLinked(exiter(kill), linked);

        assertExited(linked, kill);
      });

      it("kill through a link is a message for a process that traps exits", () => {
        const linked = spawnTrappingWaiter();

        const process = runLinked(exiter(kill), linked);

        assert.deepStrictEqual(linked.mailbox.toArray(), [
          exitMessage(process, kill),
        ]);
      });
    });

    describe("through several links", () => {
      it("end a whole chain, up to a process that traps exits", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        const process3 = spawnTrappingWaiter();
        const process4 = spawnWaiter();
        Scheduler.link(process1, process2);
        Scheduler.link(process2, process3);
        Scheduler.link(process3, process4);

        exit(process1, reason);

        assertExited(process1, reason);
        assertExited(process2, reason);

        assert.deepStrictEqual(process3.mailbox.toArray(), [
          exitMessage(process2, reason),
        ]);
        assert.deepStrictEqual(linkKeys(process3), [
          Type.encodeMapKey(process4.pid),
        ]);

        assert.strictEqual(process4.status, "waiting");
      });

      it("end a cycle", () => {
        const processes = [spawnWaiter(), spawnWaiter(), spawnWaiter()];
        Scheduler.link(processes[0], processes[1]);
        Scheduler.link(processes[1], processes[2]);
        Scheduler.link(processes[2], processes[0]);

        exit(processes[1], reason);

        processes.forEach((process) => assertExited(process, reason));
      });

      it("end a chain of 10,000 links", () => {
        const processes = Array.from({length: 10_001}, () =>
          Scheduler.spawn(identity, []),
        );

        for (let i = 1; i < processes.length; ++i) {
          Scheduler.link(processes[i - 1], processes[i]);
        }

        exit(processes[0], reason);

        assert.isTrue(
          processes.every(
            (process) =>
              process.status === "exited" && process.exitReason === reason,
          ),
        );
      });
    });

    describe("sent directly", () => {
      it("end a process with the reason", () => {
        const process = spawnWaiter();

        exit(process, reason);

        assertExited(process, reason);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("do nothing with the reason normal", () => {
        const process = spawnWaiter();

        exit(process, normal);

        assert.strictEqual(process.status, "waiting");
        assert.deepStrictEqual(process.mailbox.toArray(), []);
      });

      it("are a message for a process that traps exits, whatever the reason", () => {
        const process = spawnTrappingWaiter();

        exit(process, reason);
        exit(process, normal);

        const root = Scheduler.current();

        assert.deepStrictEqual(process.mailbox.toArray(), [
          exitMessage(root, reason),
          exitMessage(root, normal),
        ]);
      });

      it("wake a process that traps exits and waits for a message", () => {
        const process = Scheduler.spawn(
          receiver(() => true),
          [],
        );
        process.trapExit = true;
        Scheduler.run();

        exit(process, reason);
        Scheduler.run();

        assert.strictEqual(process.status, "done");

        assert.deepStrictEqual(
          process.result,
          exitMessage(Scheduler.current(), reason),
        );
      });

      it("end a process with killed for kill, trapping exits or not", () => {
        const process1 = spawnWaiter();
        const process2 = spawnTrappingWaiter();

        exit(process1, kill);
        exit(process2, kill);

        assertExited(process1, killed);
        assertExited(process2, killed);
      });

      it("reach the processes linked to a killed one with the reason killed", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        const process3 = spawnTrappingWaiter();
        Scheduler.link(process1, process2);
        Scheduler.link(process1, process3);

        exit(process1, kill);

        assertExited(process2, killed);

        assert.deepStrictEqual(process3.mailbox.toArray(), [
          exitMessage(process1, killed),
        ]);
      });

      it("do nothing to a process that ended", () => {
        const process = spawnWaiter();
        exit(process, reason);

        exit(process, kill);

        assertExited(process, reason);
      });

      it("end a queued process before it runs", () => {
        const entry = sinon.spy();
        const process = Scheduler.spawn(entry, []);

        exit(process, reason);
        Scheduler.run();

        assertExited(process, reason);
        sinon.assert.notCalled(entry);
      });

      it("end a process woken by a message before it runs again", () => {
        const process = spawnWaiter();
        Scheduler.send(process.pid, reason);

        exit(process, reason);
        Scheduler.run();

        assertExited(process, reason);
      });

      it("end a waiting process along with its receive timeout, its timers and its links", () => {
        const clock = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout", "performance"],
        });

        try {
          const onTimeout = sinon.spy();

          const process = Scheduler.spawn(
            () => Scheduler.waitForMessage(identity, 1_000, onTimeout),
            [],
          );

          Scheduler.run();

          const linked = spawnTrappingWaiter();
          Scheduler.link(process, linked);

          const ref = ERTS.uniqueReference();
          Scheduler.startTimer(ref, process.pid, reason, 500);
          assert.strictEqual(clock.countTimers(), 2);

          exit(process, reason);

          assertExited(process, reason);
          assert.strictEqual(clock.countTimers(), 0);
          assert.isNull(Scheduler.readTimer(ref));
          assert.strictEqual(linked.links.size, 0);

          clock.tick(2_000);
          Scheduler.run();
          sinon.assert.notCalled(onTimeout);
        } finally {
          Scheduler.reset();
          clock.restore();
        }
      });
    });

    describe("that reach the running process", () => {
      it("end it with the reason it sent to itself", () => {
        const process = runInProcess((self) => exit(self, reason));

        assertExited(process, reason);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("end it with normal when it sent that to itself", () => {
        const process = runInProcess((self) => exit(self, normal));

        assertExited(process, normal);
      });

      it("don't end it with normal through a link", () => {
        const process = runInProcess((self) =>
          Scheduler.exitSignal(self.pid, self, normal, "link"),
        );

        assertReturned(process);
      });

      it("don't end it with normal through an alias", () => {
        const process = runInProcess((self) =>
          Scheduler.exitSignal(self.pid, self, normal, "signal"),
        );

        assertReturned(process);
      });

      it("end it through an alias with the reason, and with killed for kill", () => {
        const process1 = runInProcess((self) =>
          Scheduler.exitSignal(self.pid, self, reason, "signal"),
        );

        const process2 = runInProcess((self) => {
          self.trapExit = true;
          Scheduler.exitSignal(self.pid, self, kill, "signal");
        });

        assertExited(process1, reason);
        assertExited(process2, killed);
      });

      it("end it with killed when it sent kill to itself, trapping exits or not", () => {
        const process1 = runInProcess((self) => exit(self, kill));

        const process2 = runInProcess((self) => {
          self.trapExit = true;
          exit(self, kill);
        });

        assertExited(process1, killed);
        assertExited(process2, killed);
      });

      it("are messages when it traps exits", () => {
        let messages;

        const process = runInProcess((self) => {
          self.trapExit = true;
          exit(self, reason);
          exit(self, normal);
          messages = self.mailbox.toArray();
        });

        assertReturned(process);

        assert.deepStrictEqual(messages, [
          exitMessage(process, reason),
          exitMessage(process, normal),
        ]);
      });

      it("end it when it kills a process it's linked to", () => {
        const linked = spawnWaiter();

        const process = runInProcess((self) => {
          Scheduler.link(self, linked);
          exit(linked, kill);
        });

        assertExited(linked, killed);
        assertExited(process, killed);
      });

      it("end it through a chain, after all the signals are delivered", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        const process3 = spawnWaiter();
        Scheduler.link(process1, process2);

        let statuses;

        const process = runInProcess((self) => {
          // Linked before process3, so its signal goes out before the one to process3.
          Scheduler.link(self, process2);
          Scheduler.link(process2, process3);

          try {
            exit(process1, reason);
          } finally {
            statuses = [process1, process2, process3, self].map(
              ({status}) => status,
            );
          }
        });

        assert.deepStrictEqual(statuses, [
          "exited",
          "exited",
          "exited",
          "running",
        ]);

        assertExited(process, reason);
      });

      it("end it once when several processes it's linked to end", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        Scheduler.link(process1, process2);

        const process = runInProcess((self) => {
          Scheduler.link(self, process1);
          Scheduler.link(self, process2);
          exit(process1, reason);
        });

        assertExited(process, reason);
      });

      it("reach the other processes it's linked to", () => {
        const linked = spawnWaiter();
        const trapping = spawnTrappingWaiter();

        const process = runInProcess((self) => {
          Scheduler.link(self, linked);
          Scheduler.link(self, trapping);
          exit(self, reason);
        });

        assertExited(linked, reason);

        assert.deepStrictEqual(trapping.mailbox.toArray(), [
          exitMessage(process, reason),
        ]);
      });

      it("aren't caught by a function that catches errors", () => {
        const catcher = sinon.spy(buildCatcher());
        catcher.catches = true;

        const process = Scheduler.spawn(
          buildCaller(() => exit(state.process, reason), catcher),
          [],
        );

        Scheduler.run();

        assertExited(process, reason);
        sinon.assert.notCalled(catcher);
      });

      it("leave the loop running the other processes", () => {
        Scheduler.spawn(() => exit(state.process, reason), []);
        const process = Scheduler.spawn(identity, [1]);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
      });
    });

    describe("to the root process", () => {
      let root;

      beforeEach(() => {
        root = Scheduler.current();
      });

      function assertIgnoredExitLogged(from, expectedReasonText) {
        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          `Process #PID<0.0.0> can't end, so it ignored an exit signal from #PID<0.${from.id}.0>\n** (exit) ${expectedReasonText}`,
        );
      }

      function assertRootLives() {
        assert.strictEqual(Scheduler.current(), root);
        assert.strictEqual(Scheduler.lookup(ERTS.INIT_PID), root);
        assert.strictEqual(root.status, "running");
        assert.isNull(root.exitReason);
        assert.isNotNull(root.mailbox);
      }

      it("through a link are logged and dropped, and the link is gone", () => {
        const other = spawnWaiter();
        const process = Scheduler.spawn(exiter(reason), []);
        Scheduler.link(root, other);
        Scheduler.link(root, process);

        Scheduler.run();

        assertIgnoredExitLogged(process, ":my_reason");
        assertRootLives();
        assert.deepStrictEqual(linkKeys(root), [Type.encodeMapKey(other.pid)]);
        assert.strictEqual(other.status, "waiting");
      });

      it("with the reason normal do nothing", () => {
        const process = Scheduler.spawn(identity, []);
        Scheduler.link(root, process);

        Scheduler.run();

        sinon.assert.notCalled(consoleErrorStub);
        assertRootLives();
        assert.strictEqual(root.links.size, 0);
      });

      it("sent by a process are logged and dropped, and the process goes on", () => {
        const process = runInProcess(() => exit(root, reason));

        assertReturned(process);
        assertIgnoredExitLogged(process, ":my_reason");
        assertRootLives();
      });

      it("build the report of an error raised in a replaced console", () => {
        assertConsoleErrorReported(consoleErrorStub, () =>
          runInProcess(() => exit(root, reason)),
        );
      });

      it("from a PID of another creation are logged with the PID as a non-local one", () => {
        NodeTable.reset();

        const from = Type.pid(NodeTable.CLIENT_NODE, [5, 0, 1]);

        runInProcess(() => Scheduler.exitSignal(from, root, reason, "link"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.0.0> can't end, so it ignored an exit signal from #PID<1.5.0>\n** (exit) :my_reason",
        );
        assertRootLives();
      });

      it("with kill are logged and dropped, trapping exits or not", () => {
        const process1 = runInProcess(() => exit(root, kill));
        assertIgnoredExitLogged(process1, ":killed");

        consoleErrorStub.resetHistory();
        root.trapExit = true;

        const process2 = runInProcess(() => exit(root, kill));
        assertIgnoredExitLogged(process2, ":killed");

        assert.deepStrictEqual(root.mailbox.toArray(), []);
        assertRootLives();
      });

      it("are delivered to the other processes even when they can't be logged", () => {
        consoleErrorStub.throws(new Error("boom"));

        const linked = spawnWaiter();
        const process = Scheduler.spawn(exiter(reason), []);
        Scheduler.link(process, root);
        Scheduler.link(process, linked);

        assert.doesNotThrow(() => Scheduler.run());

        sinon.assert.calledOnce(consoleErrorStub);
        assertExited(linked, reason);
      });

      it("are messages when it traps exits", () => {
        root.trapExit = true;

        const process = Scheduler.spawn(exiter(reason), []);
        Scheduler.link(root, process);
        Scheduler.run();

        assert.deepStrictEqual(root.mailbox.toArray(), [
          exitMessage(process, reason),
        ]);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("from its own call stop that call, with nothing logged and its links kept", () => {
        const linked = spawnWaiter();
        Scheduler.link(root, linked);
        Scheduler.send(root.pid, reason);

        for (const [sent, expected] of [
          [reason, reason],
          [normal, normal],
          [kill, killed],
        ]) {
          const error = processExitOf(() => exit(root, sent));
          assert.deepStrictEqual(error.reason, expected);
        }

        sinon.assert.notCalled(consoleErrorStub);
        assertRootLives();
        assert.strictEqual(root.links.size, 1);
        assert.deepStrictEqual(root.mailbox.toArray(), [reason]);
        assert.strictEqual(linked.status, "waiting");
      });

      it("from its own call with kill stop that call when it traps exits too", () => {
        root.trapExit = true;

        const error = processExitOf(() => exit(root, kill));

        assert.deepStrictEqual(error.reason, killed);
        assert.deepStrictEqual(root.mailbox.toArray(), []);
      });

      it("from its own call are messages when it traps exits", () => {
        root.trapExit = true;

        exit(root, reason);

        assert.deepStrictEqual(root.mailbox.toArray(), [
          exitMessage(root, reason),
        ]);
      });

      it("that come back from its own call through a chain stop that call", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        Scheduler.link(process1, process2);
        Scheduler.link(process2, root);

        const error = processExitOf(() => exit(process1, kill));

        assert.deepStrictEqual(error.reason, killed);
        assertExited(process1, killed);
        assertExited(process2, killed);
        assertRootLives();
        assert.strictEqual(root.links.size, 0);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("reset() drops its links and its flag", () => {
        root.trapExit = true;
        Scheduler.link(root, spawnWaiter());

        Scheduler.reset();

        assert.isFalse(Scheduler.current().trapExit);
        assert.isNull(Scheduler.current().links);
      });
    });

    describe("monitors", () => {
      // Makes a monitor from owner on target, and returns its reference.
      function monitor(owner, target, options) {
        const ref = ERTS.uniqueReference();

        Scheduler.monitor(
          owner,
          target,
          ref,
          Type.atom("process"),
          target.pid,
          options,
        );

        return ref;
      }

      const downMessage = (ref, process, reason) =>
        Type.tuple([
          Type.atom("DOWN"),
          ref,
          Type.atom("process"),
          process.pid,
          reason,
        ]);

      it("monitor() puts the monitor on both ends", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();

        const ref = monitor(owner, target);
        const entry = owner.monitors.get(Type.encodeMapKey(ref));

        assert.deepStrictEqual(entry, {
          ref,
          owner,
          target,
          remoteNumber: null,
          type: Type.atom("process"),
          item: target.pid,
          key: Type.encodeMapKey(ref),
          tag: null,
          priority: false,
        });

        assert.strictEqual(owner.monitors.size, 1);
        assert.deepStrictEqual([...target.monitoredBy.values()], [entry]);
        assert.isNull(owner.monitoredBy);
        assert.isNull(target.monitors);
      });

      it("monitor() makes no monitor of a process on itself", () => {
        const process = spawnWaiter();

        monitor(process, process);

        assert.isNull(process.monitors);
        assert.isNull(process.monitoredBy);
      });

      it("monitor() throws for a process that ended, and makes no monitor", () => {
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        exit(process2, reason);

        for (const [owner, target] of [
          [process1, process2],
          [process2, process1],
        ]) {
          assert.throw(
            () => monitor(owner, target),
            HologramInterpreterError,
            "can't monitor from or on a process that has ended",
          );
        }

        assert.isNull(process1.monitors);
        assert.isNull(process1.monitoredBy);
      });

      it("a monitor without a target never fires, and goes when its owner ends", () => {
        const owner = spawnWaiter();
        const ref = ERTS.uniqueReference();

        Scheduler.monitor(
          owner,
          null,
          ref,
          Type.atom("time_offset"),
          Type.atom("clock_service"),
        );

        assert.strictEqual(owner.monitors.size, 1);

        exit(owner, reason);

        assertExited(owner, reason);
      });

      for (const [name, entry, expectedReason] of [
        ["returns", identity, normal],
        ["exits", exiter(reason), reason],
        [
          "raises",
          buildThrower(new HologramBoxedError(reason)),
          Type.tuple([reason, Type.list()]),
        ],
        [
          "throws a JS error",
          buildThrower(new Error("my error")),
          Type.tuple([
            Type.tuple([Type.atom("js_error"), Type.bitstring("my error")]),
            Type.list(),
          ]),
        ],
      ]) {
        it(`a process that ${name} sends DOWN with its exit reason, and nothing of the monitor is left`, () => {
          const owner = spawnWaiter();
          const target = Scheduler.spawn(entry, []);
          const ref = monitor(owner, target);

          Scheduler.run();

          assert.deepStrictEqual(owner.mailbox.toArray(), [
            downMessage(ref, target, expectedReason),
          ]);

          assert.strictEqual(owner.monitors.size, 0);
          assert.isNull(target.monitoredBy);
        });
      }

      it("a process an exit signal ends sends DOWN with the signal's reason", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();
        const ref = monitor(owner, target);

        exit(target, kill);

        assertExited(target, killed);
        assert.deepStrictEqual(owner.mailbox.toArray(), [
          downMessage(ref, target, killed),
        ]);
      });

      it("a process ended by its own call sends DOWN", () => {
        const owner = spawnWaiter();
        let ref = null;

        const process = runInProcess((self) => {
          ref = monitor(owner, self);
          exit(self, reason);
        });

        assertExited(process, reason);
        assert.deepStrictEqual(owner.mailbox.toArray(), [
          downMessage(ref, process, reason),
        ]);
      });

      it("DOWN wakes an owner that waits for a message", () => {
        const seen = [];
        const owner = Scheduler.spawn(
          receiver(() => true, seen),
          [],
        );
        Scheduler.run();
        const target = spawnWaiter();
        const ref = monitor(owner, target);

        exit(target, reason);
        Scheduler.run();

        assert.strictEqual(owner.status, "done");
        assert.deepStrictEqual(seen, [downMessage(ref, target, reason)]);
      });

      it("the EXIT of a link comes before the DOWNs, which come oldest first", () => {
        const owner = spawnTrappingWaiter();
        const other = spawnWaiter();
        const target = spawnWaiter();

        const ref1 = monitor(owner, target);
        const ref2 = monitor(other, target);
        const ref3 = monitor(owner, target);
        Scheduler.link(owner, target);

        exit(target, reason);

        assert.deepStrictEqual(owner.mailbox.toArray(), [
          exitMessage(target, reason),
          downMessage(ref1, target, reason),
          downMessage(ref3, target, reason),
        ]);

        assert.deepStrictEqual(other.mailbox.toArray(), [
          downMessage(ref2, target, reason),
        ]);
      });

      it("an owner that goes down along with the process gets no DOWN", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();
        monitor(owner, target);
        Scheduler.link(owner, target);

        exit(target, reason);

        assertExited(target, reason);
        assertExited(owner, reason);
      });

      it("an owner that ends takes its monitors away, so they never fire", () => {
        const owner = spawnWaiter();
        const other = spawnWaiter();
        const target = spawnWaiter();
        monitor(owner, target);
        const ref = monitor(other, target);

        exit(owner, reason);

        assertExited(owner, reason);
        assert.deepStrictEqual(
          [...target.monitoredBy.values()].map((entry) => entry.owner),
          [other],
        );

        exit(target, reason);

        assert.deepStrictEqual(other.mailbox.toArray(), [
          downMessage(ref, target, reason),
        ]);
      });

      it("the root process gets DOWN like any other", () => {
        const root = Scheduler.current();
        const target = spawnWaiter();
        const ref = monitor(root, target);

        exit(target, reason);

        assert.deepStrictEqual(root.mailbox.toArray(), [
          downMessage(ref, target, reason),
        ]);

        assert.strictEqual(root.monitors.size, 0);
      });

      it("a process a link takes down sends DOWN after the process that took it down", () => {
        const owner = spawnWaiter();
        const process1 = spawnWaiter();
        const process2 = spawnWaiter();
        const ref2 = monitor(owner, process2);
        const ref1 = monitor(owner, process1);
        Scheduler.link(process1, process2);

        exit(process1, reason);

        assertExited(process2, reason);

        assert.deepStrictEqual(owner.mailbox.toArray(), [
          downMessage(ref1, process1, reason),
          downMessage(ref2, process2, reason),
        ]);
      });

      it("a monitor on the root process goes when its owner ends", () => {
        const root = Scheduler.current();
        const owner = spawnWaiter();
        monitor(owner, root);

        assert.strictEqual(root.monitoredBy.size, 1);

        exit(owner, reason);

        assertExited(owner, reason);
        assert.strictEqual(root.monitoredBy.size, 0);
      });

      it("demonitor() takes the monitor away from both ends, so it never fires", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();
        const ref = monitor(owner, target);

        assert.isTrue(Scheduler.demonitor(owner, ref));
        assert.strictEqual(owner.monitors.size, 0);
        assert.strictEqual(target.monitoredBy.size, 0);

        exit(target, reason);

        assert.deepStrictEqual(owner.mailbox.toArray(), []);
      });

      it("demonitor() takes away a monitor with no target", () => {
        const owner = spawnWaiter();
        const ref = ERTS.uniqueReference();
        Scheduler.monitor(
          owner,
          null,
          ref,
          Type.atom("time_offset"),
          Type.atom("clock_service"),
        );

        assert.isTrue(Scheduler.demonitor(owner, ref));
        assert.strictEqual(owner.monitors.size, 0);
      });

      it("demonitor() returns false for a monitor that fired or is of another owner, and for a reference of no monitor", () => {
        const owner = spawnWaiter();
        const other = spawnWaiter();
        const target1 = spawnWaiter();
        const target2 = spawnWaiter();
        const firedRef = monitor(owner, target1);
        const otherRef = monitor(other, target2);
        exit(target1, reason);

        for (const ref of [firedRef, otherRef, ERTS.uniqueReference()]) {
          assert.isFalse(Scheduler.demonitor(owner, ref));
        }

        assert.strictEqual(other.monitors.size, 1);
        assert.strictEqual(target2.monitoredBy.size, 1);
      });

      it("monitor() keeps the tag and the priority, and the tag takes the place of DOWN", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();
        const tag = Type.tuple([Type.atom("my_tag"), Type.integer(1)]);

        const ref = monitor(owner, target, {tag, priority: true});
        const entry = owner.monitors.get(Type.encodeMapKey(ref));

        assert.strictEqual(entry.tag, tag);
        assert.isTrue(entry.priority);
        assert.isNull(owner.aliases);

        exit(target, reason);

        assert.deepStrictEqual(owner.mailbox.toArray(), [
          Type.tuple([tag, ref, Type.atom("process"), target.pid, reason]),
        ]);
      });

      it("the DOWN goes ahead of the ordinary messages only for a monitor with the priority option", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();
        const ordinary = Type.atom("ordinary");
        const ref1 = monitor(owner, target);
        const ref2 = monitor(owner, target, {priority: true});
        const ref3 = monitor(owner, target, {priority: true});
        Scheduler.send(owner.pid, ordinary);

        exit(target, reason);

        assert.deepStrictEqual(owner.mailbox.toArray(), [
          downMessage(ref2, target, reason),
          downMessage(ref3, target, reason),
          ordinary,
          downMessage(ref1, target, reason),
        ]);
      });

      it("the EXIT comes before the DOWN when both have the priority option", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();
        const ordinary = Type.atom("ordinary");
        owner.trapExit = true;
        const ref = monitor(owner, target, {priority: true});
        Scheduler.link(owner, target, true);
        Scheduler.send(owner.pid, ordinary);

        exit(target, reason);

        assert.deepStrictEqual(owner.mailbox.toArray(), [
          Type.tuple([Type.atom("EXIT"), target.pid, reason]),
          downMessage(ref, target, reason),
          ordinary,
        ]);
      });

      it("monitor() makes an alias of the owner, without the monitor's priority", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();

        const ref = monitor(owner, target, {
          alias: "demonitor",
          priority: true,
        });

        assert.deepStrictEqual(Scheduler.lookupAlias(ref), {
          process: owner,
          mode: "demonitor",
          priority: false,
        });
      });

      it("monitor() makes no alias for a process and itself", () => {
        const process = spawnWaiter();

        const ref = monitor(process, process, {alias: "explicit_unalias"});

        assert.isNull(Scheduler.lookupAlias(ref));
        assert.isNull(process.aliases);
      });

      it("demonitor() and the DOWN take the alias away, unless its mode is explicit_unalias", () => {
        for (const [mode, isKept] of [
          ["explicit_unalias", true],
          ["demonitor", false],
          ["reply_demonitor", false],
        ]) {
          const owner = spawnWaiter();
          const target = spawnWaiter();
          const demonitoredRef = monitor(owner, target, {alias: mode});
          const firedRef = monitor(owner, target, {alias: mode});

          assert.isTrue(Scheduler.demonitor(owner, demonitoredRef));
          assert.isNotNull(Scheduler.lookupAlias(firedRef));
          exit(target, reason);

          for (const ref of [demonitoredRef, firedRef]) {
            assert.strictEqual(Scheduler.lookupAlias(ref) !== null, isKept);
          }

          assert.strictEqual(owner.aliases.size, isKept ? 2 : 0);
        }
      });

      it("sendToAlias() takes a reply_demonitor alias away with its monitor, and leaves the other modes", () => {
        for (const [mode, isKept] of [
          ["explicit_unalias", true],
          ["demonitor", true],
          ["reply_demonitor", false],
        ]) {
          const owner = spawnWaiter();
          const target = spawnWaiter();
          const ref = monitor(owner, target, {alias: mode});
          const message = Type.atom("my_message");

          Scheduler.sendToAlias(ref, message);

          assert.deepStrictEqual(owner.mailbox.toArray(), [message]);
          assert.strictEqual(Scheduler.lookupAlias(ref) !== null, isKept);
          assert.strictEqual(owner.monitors.size, isKept ? 1 : 0);
          assert.strictEqual(target.monitoredBy.size, isKept ? 1 : 0);
        }
      });

      it("unalias() leaves the monitor, which still fires", () => {
        const owner = spawnWaiter();
        const target = spawnWaiter();
        const ref = monitor(owner, target, {alias: "reply_demonitor"});

        assert.isTrue(Scheduler.unalias(owner, ref));
        exit(target, reason);

        assert.deepStrictEqual(owner.mailbox.toArray(), [
          downMessage(ref, target, reason),
        ]);
      });
    });
  });

  describe("aliases", () => {
    const message1 = Type.atom("my_message_1");
    const message2 = Type.atom("my_message_2");

    // Makes an alias of the process, and returns its reference.
    function alias(process, mode = "explicit_unalias", priority = false) {
      const ref = ERTS.uniqueReference();
      Scheduler.alias(process, ref, mode, priority);

      return ref;
    }

    function spawnPaused() {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();

      return process;
    }

    it("alias() makes an alias of the process, which lookupAlias() finds", () => {
      const process = spawnPaused();

      const ref1 = alias(process);
      const ref2 = alias(process, "reply", true);

      assert.deepStrictEqual(Scheduler.lookupAlias(ref1), {
        process,
        mode: "explicit_unalias",
        priority: false,
      });

      assert.deepStrictEqual(Scheduler.lookupAlias(ref2), {
        process,
        mode: "reply",
        priority: true,
      });

      assert.deepStrictEqual(
        [...process.aliases],
        [Type.encodeMapKey(ref1), Type.encodeMapKey(ref2)],
      );
    });

    it("alias() throws for a process that ended, and makes no alias", () => {
      const process = Scheduler.spawn(identity, []);
      Scheduler.run();
      const ref = ERTS.uniqueReference();

      assert.throw(
        () => Scheduler.alias(process, ref, "explicit_unalias", false),
        HologramInterpreterError,
        "can't make an alias of a process that has ended",
      );

      assert.isNull(Scheduler.lookupAlias(ref));
      assert.isNull(process.aliases);
    });

    it("lookupAlias() gives null for a reference of no alias", () => {
      assert.isNull(Scheduler.lookupAlias(ERTS.uniqueReference()));
    });

    it("a reference of another node or page load is no alias, and isn't added to the node table", () => {
      const process = Scheduler.current();
      const ref = alias(process);

      const sequenceBefore = NodeTable.sequence;

      for (const [node, creation] of [
        ["my_other_node@my_host", ref.creation],
        [NodeTable.CLIENT_NODE, ref.creation + 1],
      ]) {
        const otherRef = Type.reference(node, creation, ref.idWords);

        assert.isNull(Scheduler.lookupAlias(otherRef));
        assert.isFalse(Scheduler.unalias(process, otherRef));
        Scheduler.sendToAlias(otherRef, message1);
      }

      assert.strictEqual(NodeTable.sequence, sequenceBefore);
      assert.deepStrictEqual(process.mailbox.toArray(), []);
      assert.isNotNull(Scheduler.lookupAlias(ref));
    });

    it("sendToAlias() sends any number of messages to an explicit_unalias alias", () => {
      const process = spawnPaused();
      const ref = alias(process);

      Scheduler.sendToAlias(ref, message1);
      Scheduler.sendToAlias(ref, message2);

      assert.deepStrictEqual(process.mailbox.toArray(), [message1, message2]);
      assert.isNotNull(Scheduler.lookupAlias(ref));
    });

    it("sendToAlias() sends one message to a reply alias, and takes the alias away", () => {
      const process = spawnPaused();
      const ref = alias(process, "reply");
      const otherRef = alias(process, "reply");

      Scheduler.sendToAlias(ref, message1);
      Scheduler.sendToAlias(ref, message2);

      assert.deepStrictEqual(process.mailbox.toArray(), [message1]);
      assert.isNull(Scheduler.lookupAlias(ref));

      assert.deepStrictEqual(
        [...process.aliases],
        [Type.encodeMapKey(otherRef)],
      );
    });

    it("sendToAlias() wakes a process that waits for a message", () => {
      const process = Scheduler.spawn(
        receiver(() => true),
        [],
      );
      Scheduler.run();

      Scheduler.sendToAlias(alias(process), message1);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, message1);
    });

    it("sendToAlias() drops a message to a reference of no alias", () => {
      Scheduler.sendToAlias(ERTS.uniqueReference(), message1);

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("unalias() takes the alias away, once", () => {
      const process = spawnPaused();
      const ref = alias(process);

      assert.isTrue(Scheduler.unalias(process, ref));
      assert.isFalse(Scheduler.unalias(process, ref));

      Scheduler.sendToAlias(ref, message1);

      assert.isNull(Scheduler.lookupAlias(ref));
      assert.strictEqual(process.aliases.size, 0);
      assert.deepStrictEqual(process.mailbox.toArray(), []);
    });

    it("unalias() leaves an alias of another process", () => {
      const process = spawnPaused();
      const otherProcess = spawnPaused();
      const ref = alias(process);
      const otherRef = alias(otherProcess);

      assert.isFalse(Scheduler.unalias(otherProcess, ref));
      assert.isFalse(Scheduler.unalias(Scheduler.current(), otherRef));

      assert.strictEqual(Scheduler.lookupAlias(ref).process, process);
      assert.strictEqual(Scheduler.lookupAlias(otherRef).process, otherProcess);
    });

    it("the end of a process takes its aliases away, and only its own", () => {
      const process = spawnPaused();
      const otherProcess = spawnPaused();
      const refs = [alias(process), alias(process, "reply")];
      const otherRef = alias(otherProcess);

      Scheduler.resume(process);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.isNull(process.aliases);

      for (const ref of refs) {
        assert.isNull(Scheduler.lookupAlias(ref));
        Scheduler.sendToAlias(ref, message1);
      }

      assert.strictEqual(Scheduler.lookupAlias(otherRef).process, otherProcess);
    });
  });

  describe("takesPriorityMessages()", () => {
    function spawnPaused() {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();

      return process;
    }

    it("is false for a process with no alias, link or monitor", () => {
      assert.isFalse(Scheduler.takesPriorityMessages(spawnPaused()));
    });

    it("is true while the process has an alias made with the priority option", () => {
      const process = spawnPaused();
      Scheduler.alias(process, ERTS.uniqueReference(), "reply", false);
      assert.isFalse(Scheduler.takesPriorityMessages(process));

      const ref = ERTS.uniqueReference();
      Scheduler.alias(process, ref, "explicit_unalias", true);
      assert.isTrue(Scheduler.takesPriorityMessages(process));

      Scheduler.unalias(process, ref);
      assert.isFalse(Scheduler.takesPriorityMessages(process));
    });

    it("is true while the process has its side of a link made with the priority option", () => {
      const process = spawnPaused();
      const linked = spawnPaused();

      Scheduler.link(process, linked, true);
      assert.isTrue(Scheduler.takesPriorityMessages(process));
      assert.isFalse(Scheduler.takesPriorityMessages(linked));

      Scheduler.link(process, linked);
      assert.isFalse(Scheduler.takesPriorityMessages(process));
    });

    it("is false for a link made with the priority option that is being unlinked", () => {
      const process = spawnPaused();
      Scheduler.link(process, spawnPaused(), true);

      // The unlink waits for the answer of a process on another slot.
      const [link] = process.links.values();
      link.unlinkId = 1;

      assert.isFalse(Scheduler.takesPriorityMessages(process));
    });

    it("is true while the process has a monitor made with the priority option", () => {
      const owner = spawnPaused();
      const target = spawnPaused();
      const ref = ERTS.uniqueReference();

      Scheduler.monitor(owner, target, ref, Type.atom("process"), target.pid, {
        alias: "explicit_unalias",
        priority: true,
      });

      assert.isTrue(Scheduler.takesPriorityMessages(owner));
      assert.isFalse(Scheduler.takesPriorityMessages(target));

      // The alias stays, but without the priority
      Scheduler.demonitor(owner, ref);
      assert.strictEqual(owner.aliases.size, 1);
      assert.isFalse(Scheduler.takesPriorityMessages(owner));
    });
  });

  describe("registered names", () => {
    const message = Type.atom("my_message");
    const name = Type.atom("my_name");
    const otherName = Type.atom("other_name");

    // The standard output devices always have a name.
    const deviceNames = StandardDevices.registeredNames();

    // A block that throws a JS error.
    const thrower = buildThrower(new Error("my error"));

    it("registers a spawned process", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.register(name, process);

      assert.strictEqual(process.registeredName, name);
      assert.strictEqual(Scheduler.lookupName(name), process);
      assert.deepStrictEqual(Scheduler.registeredNames(), [
        ...deviceNames,
        name,
      ]);
    });

    it("registers the root process", () => {
      const root = Scheduler.current();

      Scheduler.register(name, root);

      assert.strictEqual(root.registeredName, name);
      assert.strictEqual(Scheduler.lookupName(name), root);
      assert.deepStrictEqual(Scheduler.registeredNames(), [
        ...deviceNames,
        name,
      ]);
    });

    it("keeps several names at once", () => {
      const process = Scheduler.spawn(pauser, []);
      const otherProcess = Scheduler.spawn(pauser, []);

      Scheduler.register(name, process);
      Scheduler.register(otherName, otherProcess);

      assert.strictEqual(Scheduler.lookupName(name), process);
      assert.strictEqual(Scheduler.lookupName(otherName), otherProcess);
      assert.deepStrictEqual(Scheduler.registeredNames(), [
        ...deviceNames,
        name,
        otherName,
      ]);
    });

    it("lookupName() gives null and registeredNames() only the standard output devices when nobody else has a name", () => {
      assert.isNull(Scheduler.lookupName(name));
      assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);
    });

    it("unregister() frees the name", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.register(name, process);

      assert.isTrue(Scheduler.unregister(name));

      assert.isNull(process.registeredName);
      assert.isNull(Scheduler.lookupName(name));
      assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);
    });

    it("unregister() gives false for a name nobody has", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.register(name, process);

      assert.isFalse(Scheduler.unregister(otherName));
      assert.strictEqual(Scheduler.lookupName(name), process);

      Scheduler.unregister(name);

      assert.isFalse(Scheduler.unregister(name));
    });

    it("registers a process under a new name after unregister()", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.register(name, process);
      Scheduler.unregister(name);
      Scheduler.register(otherName, process);

      assert.strictEqual(process.registeredName, otherName);
      assert.isNull(Scheduler.lookupName(name));
      assert.strictEqual(Scheduler.lookupName(otherName), process);
    });

    it("sendToName() sends the message to the process with the name", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.register(name, process);

      assert.isTrue(Scheduler.sendToName(name, message));

      assert.deepStrictEqual(process.mailbox.toArray(), [message]);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("sendToName() wakes a process that waits for a message", () => {
      const process = Scheduler.spawn(
        receiver(() => true),
        [],
      );

      Scheduler.register(name, process);
      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      assert.isTrue(Scheduler.sendToName(name, message));
      assert.strictEqual(process.status, "runnable");

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, message);
    });

    it("sendToName() gives false for a name nobody has", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.register(name, process);

      assert.isFalse(Scheduler.sendToName(otherName, message));

      assert.deepStrictEqual(process.mailbox.toArray(), []);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    for (const [status, entry] of [
      ["done", identity],
      ["failed", thrower],
    ]) {
      it(`frees the name of a process that is ${status}`, () => {
        const process = Scheduler.spawn(entry, []);
        Scheduler.register(name, process);

        Scheduler.run();

        assert.strictEqual(process.status, status);
        assert.isNull(process.registeredName);
        assert.isNull(Scheduler.lookupName(name));
        assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);

        const nextProcess = Scheduler.spawn(pauser, []);
        Scheduler.register(name, nextProcess);

        assert.strictEqual(Scheduler.lookupName(name), nextProcess);
      });
    }

    it("frees the name of a waiting process that an exit signal ends, before its monitors get DOWN", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.register(name, process);
      Scheduler.run();

      const owner = Scheduler.current();
      const type = Type.atom("process");
      const ref = ERTS.uniqueReference();
      Scheduler.monitor(owner, process, ref, type, process.pid);

      let isNameFree = null;
      const add = owner.mailbox.add;

      owner.mailbox.add = (...args) => {
        isNameFree = Scheduler.lookupName(name) === null;
        return add.apply(owner.mailbox, args);
      };

      Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("boom"), "exit");

      assert.strictEqual(process.status, "exited");
      assert.isTrue(isNameFree);
      assert.isNull(process.registeredName);
      assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);
    });

    it("keeps the names of the others when a process without a name ends", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.register(name, process);
      const unnamedProcess = Scheduler.spawn(identity, []);

      Scheduler.run();

      assert.strictEqual(unnamedProcess.status, "done");
      assert.strictEqual(Scheduler.lookupName(name), process);
      assert.strictEqual(process.registeredName, name);
    });

    it("keeps a name another process took over when its earlier owner ends", () => {
      const process = Scheduler.spawn(identity, []);
      const nextProcess = Scheduler.spawn(pauser, []);

      Scheduler.register(name, process);
      Scheduler.unregister(name);
      Scheduler.register(name, nextProcess);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(Scheduler.lookupName(name), nextProcess);
    });
  });

  describe("group leaders", () => {
    const pid1 = clientPid(100);
    const pid2 = clientPid(101);

    afterEach(() => {
      StandardDevices.reset();
    });

    it("the root process has the user device by default", () => {
      assert.strictEqual(
        Scheduler.current().groupLeader,
        StandardDevices.userPid,
      );
    });

    it("the standard output devices have the user device", () => {
      Scheduler.current().groupLeader = pid1;

      for (const pid of [
        StandardDevices.userPid,
        StandardDevices.standardErrorPid,
      ]) {
        assert.strictEqual(
          Scheduler.lookup(pid).groupLeader,
          StandardDevices.userPid,
        );
      }
    });

    it("a process spawned outside the loop has the one of the root process", () => {
      Scheduler.current().groupLeader = pid1;

      assert.strictEqual(Scheduler.spawn(identity, []).groupLeader, pid1);
    });

    it("a process spawned by another has the one of its parent", () => {
      let child = null;

      const parent = Scheduler.spawn((stack) => {
        child = Scheduler.spawn(identity, []);
        return stack.pop();
      }, []);

      parent.groupLeader = pid1;
      Scheduler.run();

      assert.strictEqual(child.groupLeader, pid1);

      assert.strictEqual(
        Scheduler.current().groupLeader,
        StandardDevices.userPid,
      );
    });

    it("a process spawned in a call from JS has the one of the process that makes the call", () => {
      let child = null;

      const parent = Scheduler.spawn((stack) => {
        Scheduler.callEntry((innerStack) => {
          child = Scheduler.spawn(identity, []);
          return innerStack.pop();
        }, []);

        return stack.pop();
      }, []);

      parent.groupLeader = pid1;
      Scheduler.run();

      assert.strictEqual(child.groupLeader, pid1);
    });

    it("a later change of the parent's doesn't reach the child, nor the other way", () => {
      const root = Scheduler.current();
      const child = Scheduler.spawn(identity, []);

      root.groupLeader = pid1;
      assert.strictEqual(child.groupLeader, StandardDevices.userPid);

      child.groupLeader = pid2;
      assert.strictEqual(root.groupLeader, pid1);
    });

    it("reset() gives the root process the user device again", () => {
      Scheduler.current().groupLeader = pid1;

      Scheduler.reset();

      assert.strictEqual(
        Scheduler.current().groupLeader,
        StandardDevices.userPid,
      );
    });
  });

  describe("origins", () => {
    const origin1 = {epoch: 1, actorKeyChanges: 0};
    const origin2 = {epoch: 2, actorKeyChanges: 3};

    // Spawns a process with the origin, which runs the function and ends.
    function spawnWithOrigin(origin, fun) {
      const process = Scheduler.spawn((stack) => {
        fun();
        return stack.pop();
      }, []);

      process.origin = origin;

      return process;
    }

    afterEach(() => {
      ERTS.pageOrigin = null;
    });

    it("the root process has none of its own", () => {
      ERTS.pageOrigin = () => origin1;

      assert.isUndefined(Scheduler.current().origin);
    });

    it("the standard output devices have none", () => {
      ERTS.pageOrigin = () => origin1;

      assert.isNull(Scheduler.lookup(StandardDevices.userPid).origin);
    });

    it("a process spawned outside the loop has the page's of the moment", () => {
      ERTS.pageOrigin = () => origin1;
      const process1 = Scheduler.spawn(identity, []);

      ERTS.pageOrigin = () => origin2;
      const process2 = Scheduler.spawn(identity, []);

      assert.strictEqual(process1.origin, origin1);
      assert.strictEqual(process2.origin, origin2);
    });

    it("a process spawned outside the loop has none without a page", () => {
      assert.isNull(Scheduler.spawn(identity, []).origin);
    });

    it("a process spawned by another has the one of its parent, and so does its own child", () => {
      ERTS.pageOrigin = () => origin2;
      let child = null;
      let grandchild = null;

      spawnWithOrigin(origin1, () => {
        child = Scheduler.spawn((stack) => {
          grandchild = Scheduler.spawn(identity, []);
          return stack.pop();
        }, []);
      });

      Scheduler.run();

      assert.strictEqual(child.origin, origin1);
      assert.strictEqual(grandchild.origin, origin1);
    });

    it("a process whose parent has ended passes the parent's on", () => {
      ERTS.pageOrigin = () => origin2;
      let child = null;
      let grandchild = null;

      const parent = spawnWithOrigin(origin1, () => {
        child = Scheduler.spawn(
          () =>
            Scheduler.pause((stack) => {
              grandchild = Scheduler.spawn(identity, []);
              return stack.pop();
            }),
          [],
        );
      });

      Scheduler.run();
      assert.strictEqual(parent.status, "done");

      Scheduler.resume(child);
      Scheduler.run();

      assert.strictEqual(grandchild.origin, origin1);
    });

    it("a process spawned by one with none has none", () => {
      ERTS.pageOrigin = () => origin1;
      let child = null;

      spawnWithOrigin(null, () => {
        child = Scheduler.spawn(identity, []);
      });

      Scheduler.run();

      assert.isNull(child.origin);
    });
  });

  describe("standard output devices", () => {
    const userName = Type.atom("user");
    const standardErrorName = Type.atom("standard_error");
    const ok = Type.atom("ok");
    const replyAs = Type.atom("my_ref");

    // Each device's name, and a function for its PID, since the page load's creation can still change.
    const devices = [
      ["user", userName, () => StandardDevices.userPid],
      [
        "standard_error",
        standardErrorName,
        () => StandardDevices.standardErrorPid,
      ],
    ];

    let printed;

    beforeEach(() => {
      printed = [];
      StandardDevices.reset();

      StandardDevices.terminal = {
        write: (text, device) => printed.push([device, text]),
      };
    });

    afterEach(() => {
      StandardDevices.reset();
    });

    function ioReply(reply) {
      return Type.tuple([Type.atom("io_reply"), replyAs, reply]);
    }

    function ioRequest(from, request) {
      return Type.tuple([Type.atom("io_request"), from, replyAs, request]);
    }

    function putChars(text) {
      return Type.tuple([
        Type.atom("put_chars"),
        Type.atom("unicode"),
        Type.bitstring(text),
      ]);
    }

    function spawnWaiter() {
      const process = Scheduler.spawn(
        receiver(() => false),
        [],
      );

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      return process;
    }

    function assertDeviceLives(name, pid) {
      const device = Scheduler.lookup(pid);

      assert.isNotNull(device);
      assert.strictEqual(Scheduler.lookupName(name), device);
      assert.isNull(device.exitReason);
      assert.deepStrictEqual(device.mailbox.toArray(), []);

      Scheduler.send(pid, ioRequest(ERTS.INIT_PID, putChars("alive")));
      assert.deepStrictEqual(printed.pop(), [Type.atomToString(name), "alive"]);
    }

    for (const [title, name, getPid] of devices) {
      describe(title, () => {
        it("is found by its PID first", () => {
          const device = Scheduler.lookup(getPid());

          assert.strictEqual(device.pid, getPid());
          assert.strictEqual(Type.atomToString(device.registeredName), title);
          assert.strictEqual(Scheduler.lookupName(name), device);
        });

        it("is found by its name first", () => {
          const device = Scheduler.lookupName(name);

          assert.strictEqual(device.pid, getPid());
          assert.strictEqual(Scheduler.lookup(getPid()), device);
        });

        it("is found again after reset()", () => {
          const device = Scheduler.lookup(getPid());
          Scheduler.unregister(name);

          Scheduler.reset();

          assert.notStrictEqual(Scheduler.lookup(getPid()), device);
          assertDeviceLives(name, getPid());
        });

        it("replies to the root process before the send returns", () => {
          Scheduler.send(getPid(), ioRequest(ERTS.INIT_PID, putChars("abc")));

          assert.deepStrictEqual(printed, [[title, "abc"]]);
          assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [
            ioReply(ok),
          ]);
        });

        it("replies to a message sent to its name", () => {
          const isSent = Scheduler.sendToName(
            name,
            ioRequest(ERTS.INIT_PID, putChars("abc")),
          );

          assert.isTrue(isSent);
          assert.deepStrictEqual(printed, [[title, "abc"]]);
          assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [
            ioReply(ok),
          ]);
        });

        it("replies to a spawned process before the send returns", () => {
          let messages = null;

          const process = Scheduler.spawn(() => {
            Scheduler.send(
              getPid(),
              ioRequest(state.process.pid, putChars("abc")),
            );
            messages = state.process.mailbox.toArray();

            return state.stack.pop();
          }, []);

          Scheduler.run();

          assert.strictEqual(process.status, "done");
          assert.deepStrictEqual(printed, [[title, "abc"]]);
          assert.deepStrictEqual(messages, [ioReply(ok)]);
        });

        it("isn't ended by an exit signal", () => {
          const device = Scheduler.lookup(getPid());

          for (const reason of ["kill", "normal", "my_reason"]) {
            Scheduler.exitSignal(
              ERTS.INIT_PID,
              device,
              Type.atom(reason),
              "exit",
            );
          }

          assertDeviceLives(name, getPid());
          sinon.assert.notCalled(consoleErrorStub);
        });

        it("isn't ended by a process linked to it, which ends cleanly", () => {
          const device = Scheduler.lookup(getPid());
          const process = spawnWaiter();
          Scheduler.link(process, device);
          assert.strictEqual(device.links.size, 1);

          Scheduler.exitSignal(
            ERTS.INIT_PID,
            process,
            Type.atom("my_reason"),
            "exit",
          );

          assert.strictEqual(process.status, "exited");
          assert.strictEqual(device.links.size, 0);
          assertDeviceLives(name, getPid());
        });

        it("has monitors that don't fire, and go when their owner ends", () => {
          const device = Scheduler.lookup(getPid());
          const owner = spawnWaiter();

          Scheduler.monitor(
            owner,
            device,
            ERTS.uniqueReference(),
            Type.atom("process"),
            device.pid,
          );

          Scheduler.exitSignal(
            ERTS.INIT_PID,
            device,
            Type.atom("kill"),
            "exit",
          );

          assert.deepStrictEqual(owner.mailbox.toArray(), []);
          assert.strictEqual(device.monitoredBy.size, 1);

          Scheduler.exitSignal(ERTS.INIT_PID, owner, Type.atom("kill"), "exit");

          assert.strictEqual(owner.status, "exited");
          assert.strictEqual(device.monitoredBy.size, 0);
        });
      });
    }

    it("reply to the process the request names, and wake it", () => {
      const process = Scheduler.spawn(
        receiver(() => true),
        [],
      );

      Scheduler.run();
      Scheduler.send(
        StandardDevices.userPid,
        ioRequest(process.pid, putChars("abc")),
      );
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, ioReply(ok));
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("drop the reply to a process that ended or is a device", () => {
      const process = Scheduler.spawn(identity, []);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      for (const from of [process.pid, StandardDevices.standardErrorPid]) {
        Scheduler.send(
          StandardDevices.userPid,
          ioRequest(from, putChars("abc")),
        );
      }

      assert.deepStrictEqual(printed, [
        ["user", "abc"],
        ["user", "abc"],
      ]);

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("drop other messages", () => {
      const from = ERTS.INIT_PID;
      const request = putChars("abc");

      for (const message of [
        Type.atom("io_request"),
        Type.tuple([]),
        Type.tuple([Type.atom("io_request"), from, replyAs]),
        Type.tuple([Type.atom("my_request"), from, replyAs, request]),
        Type.tuple([Type.integer(1), from, replyAs, request]),
      ]) {
        Scheduler.send(StandardDevices.userPid, message);
      }

      assert.deepStrictEqual(printed, []);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);

      assert.deepStrictEqual(
        Scheduler.lookup(StandardDevices.userPid).mailbox.toArray(),
        [],
      );
    });

    describe("a request that doesn't give its sender by a PID", () => {
      const clientNode = Type.atom("hologram_client");
      const myName = Type.atom("my_name");

      beforeEach(() => {
        Scheduler.register(myName, Scheduler.current());
      });

      it("is answered by user when it gives a name", () => {
        for (const from of [myName, Type.tuple([myName, clientNode])]) {
          Scheduler.send(
            StandardDevices.userPid,
            ioRequest(from, putChars("abc")),
          );
        }

        assert.deepStrictEqual(printed, [
          ["user", "abc"],
          ["user", "abc"],
        ]);

        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [
          ioReply(ok),
          ioReply(ok),
        ]);
      });

      it("is answered by user when it gives an alias", () => {
        const alias = ERTS.uniqueReference();
        Scheduler.alias(Scheduler.current(), alias, "reply");

        // The first reply takes the alias away.
        for (const text of ["abc", "xyz"]) {
          Scheduler.send(
            StandardDevices.userPid,
            ioRequest(alias, putChars(text)),
          );
        }

        assert.deepStrictEqual(printed, [
          ["user", "abc"],
          ["user", "xyz"],
        ]);

        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [
          ioReply(ok),
        ]);
      });

      it("is printed by user also when the reply can't be sent", () => {
        const otherName = Type.atom("other_name");

        const senders = [
          otherName,
          Type.tuple([otherName, clientNode]),
          Type.tuple([myName, Type.atom("a@b")]),
          Type.tuple([myName, Type.integer(1)]),
          Type.tuple([Type.integer(1), clientNode]),
          Type.tuple([myName]),
          ERTS.uniqueReference(),
          Type.integer(1),
          userName,
          standardErrorName,
        ];

        for (const from of senders) {
          Scheduler.send(
            StandardDevices.userPid,
            ioRequest(from, putChars("abc")),
          );
        }

        assert.deepStrictEqual(
          printed,
          senders.map(() => ["user", "abc"]),
        );

        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
      });

      it("can't ask user for input", () => {
        const request = Type.tuple([
          Type.atom("get_line"),
          Type.atom("unicode"),
          Type.bitstring("> "),
        ]);

        Scheduler.send(StandardDevices.userPid, ioRequest(myName, request));

        assert.deepStrictEqual(printed, []);
        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [
          ioReply(Type.tuple([Type.atom("error"), Type.atom("request")])),
        ]);
      });

      it("is dropped by standard_error", () => {
        for (const from of [
          myName,
          Type.tuple([myName, clientNode]),
          ERTS.uniqueReference(),
        ]) {
          Scheduler.send(
            StandardDevices.standardErrorPid,
            ioRequest(from, putChars("abc")),
          );
        }

        assert.deepStrictEqual(printed, []);
        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
      });
    });

    it("run a compiled function that a request names inside the block that sends", () => {
      const calls = [];

      const entry = () => {
        calls.push(state.process?.pid ?? null);
        state.stack.push(x[0], (stack) => {
          x[0] = Type.list([stack.pop(), x[0]]);
          return stack.pop();
        });
        x[0] = Type.bitstring("b");

        return identity;
      };

      const applyStub = sinon
        .stub(Interpreter, "applySync")
        .callsFake((_module, _fun, args) =>
          Scheduler.callEntry(entry, Type.listToArray(args)),
        );

      const request = Type.tuple([
        Type.atom("put_chars"),
        Type.atom("unicode"),
        Type.atom("my_module"),
        Type.atom("my_fun"),
        Type.list([Type.bitstring("a")]),
      ]);

      const process = Scheduler.spawn((stack) => {
        const depth = stack.length;
        Scheduler.send(
          StandardDevices.userPid,
          ioRequest(state.process.pid, request),
        );
        assert.strictEqual(state.stack, stack);
        assert.strictEqual(stack.length, depth);

        return receiver(() => true);
      }, []);

      Scheduler.run();
      Scheduler.send(
        StandardDevices.userPid,
        ioRequest(ERTS.INIT_PID, request),
      );

      sinon.assert.calledTwice(applyStub);
      assert.deepStrictEqual(calls, [process.pid, null]);

      assert.deepStrictEqual(printed, [
        ["user", "ab"],
        ["user", "ab"],
      ]);

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, ioReply(ok));

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [
        ioReply(ok),
      ]);
    });

    it("answer a message timer's message", () => {
      const clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      try {
        Scheduler.startTimer(
          ERTS.uniqueReference(),
          StandardDevices.userPid,
          ioRequest(ERTS.INIT_PID, putChars("abc")),
          100,
        );

        clock.tick(101);

        assert.deepStrictEqual(printed, [["user", "abc"]]);

        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [
          ioReply(ok),
        ]);
      } finally {
        Scheduler.reset();
        clock.restore();
      }
    });

    it("lose a name that is unregistered before anything looked for them", () => {
      assert.isTrue(Scheduler.unregister(userName));
      assert.isNull(Scheduler.lookupName(userName));
    });

    it("lose a name to another process once it's unregistered", () => {
      const process = Scheduler.spawn(pauser, []);

      assert.isTrue(Scheduler.unregister(userName));
      assert.isNull(Scheduler.lookupName(userName));
      assert.isNotNull(Scheduler.lookup(StandardDevices.userPid));

      Scheduler.register(userName, process);

      assert.strictEqual(Scheduler.lookupName(userName), process);
    });
  });

  for (const [nameText, trapsExits] of [
    ["elixir_config", false],
    ["elixir_sup", true],
    ["erl_signal_server", true],
    ["global_name_server", true],
    ["kernel_sup", true],
  ]) {
    describe(`${nameText}, started on demand`, () => {
      const deviceNames = StandardDevices.registeredNames();
      const name = Type.atom(nameText);
      const message = Type.atom("my_message");
      const moduleJsName = Interpreter.moduleJsName("hologram_kernel");

      // Stands in for the compiled module: notes the args it's started with, then pauses.
      function defineKernel() {
        Interpreter.definePausableFunction(
          "hologram_kernel",
          `start_${nameText}`,
          0,
          () => {
            startArgs.push([...x]);
            return pauser();
          },
        );
      }

      let startArgs;

      beforeEach(() => {
        startArgs = [];
      });

      afterEach(() => {
        delete globalThis[moduleJsName];
      });

      it("isn't there without its code, and starts once the code is loaded", () => {
        assert.isNull(Scheduler.lookupName(name));

        defineKernel();

        assert.isNotNull(Scheduler.lookupName(name));
      });

      it("isn't there when its module doesn't have the function that starts it", () => {
        Interpreter.definePausableFunction("hologram_kernel", "run", 2, pauser);

        assert.isNull(Scheduler.lookupName(name));
        assert.isFalse(Scheduler.sendToName(name, message));
        assert.isFalse(Scheduler.unregister(name));
      });

      it("starts registered when it's looked up, without args", () => {
        defineKernel();
        assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);

        const process = Scheduler.lookupName(name);

        assert.strictEqual(process.status, "runnable");
        assert.strictEqual(Scheduler.lookup(process.pid), process);
        assert.deepStrictEqual(Scheduler.registeredNames(), [
          ...deviceNames,
          name,
        ]);

        Scheduler.run();

        assert.strictEqual(process.status, "waiting");
        assert.deepStrictEqual(startArgs, [[]]);
      });

      it(`${trapsExits ? "traps" : "doesn't trap"} exits before its first run`, () => {
        defineKernel();

        const process = Scheduler.lookupName(name);

        assert.strictEqual(process.status, "runnable");
        assert.strictEqual(process.trapExit, trapsExits);

        Scheduler.exitSignal(
          ERTS.INIT_PID,
          process,
          Type.atom("my_reason"),
          "exit",
        );

        assert.strictEqual(process.status, trapsExits ? "runnable" : "exited");
      });

      it("has user as its group leader, whatever the asker's is", () => {
        defineKernel();
        Scheduler.current().groupLeader = Scheduler.spawn(pauser, []).pid;

        const process = Scheduler.lookupName(name);

        assert.strictEqual(process.groupLeader, StandardDevices.userPid);
      });

      it("has no origin, whatever the asker's is, and neither has what it spawns", () => {
        let child = null;

        Interpreter.definePausableFunction(
          "hologram_kernel",
          `start_${nameText}`,
          0,
          () => {
            child = Scheduler.spawn(identity, []);
            return pauser();
          },
        );

        let server = null;

        Scheduler.start(
          () => {
            server = Scheduler.lookupName(name);
          },
          [],
          {origin: {epoch: 1, actorKeyChanges: 0}},
        );

        Scheduler.run();

        assert.isNull(server.origin);
        assert.isNull(server.parent);
        assert.isFalse(server.worksForPage);
        assert.isNull(child.origin);
      });

      it("starts once", () => {
        defineKernel();

        const process = Scheduler.lookupName(name);
        assert.strictEqual(Scheduler.lookupName(name), process);

        Scheduler.run();

        assert.strictEqual(Scheduler.lookupName(name), process);
        assert.strictEqual(startArgs.length, 1);
      });

      it("starts when a message is sent to its name, and gets the message", () => {
        defineKernel();

        assert.isTrue(Scheduler.sendToName(name, message));

        assert.deepStrictEqual(Scheduler.lookupName(name).mailbox.toArray(), [
          message,
        ]);
      });

      it("doesn't start when another name is looked up", () => {
        defineKernel();

        assert.isNull(Scheduler.lookupName(Type.atom("my_name")));
        assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);
      });

      it("doesn't start when its name is unregistered", () => {
        defineKernel();

        assert.isFalse(Scheduler.unregister(name));
        assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);

        Scheduler.run();

        assert.deepStrictEqual(startArgs, []);
      });

      it("doesn't start again while it lives without its name", () => {
        defineKernel();
        const process = Scheduler.lookupName(name);
        Scheduler.run();

        assert.isTrue(Scheduler.unregister(name));
        assert.isNull(Scheduler.lookupName(name));
        assert.strictEqual(process.status, "waiting");

        Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("kill"), "exit");

        assert.isNotNull(Scheduler.lookupName(name));
      });

      it("starts again after it ended", () => {
        defineKernel();
        const process = Scheduler.lookupName(name);
        Scheduler.run();

        Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("kill"), "exit");
        assert.strictEqual(process.status, "exited");
        assert.deepStrictEqual(Scheduler.registeredNames(), deviceNames);

        const nextProcess = Scheduler.lookupName(name);

        assert.notStrictEqual(nextProcess, process);
        assert.strictEqual(nextProcess.status, "runnable");
        assert.strictEqual(Scheduler.lookupName(name), nextProcess);
      });
    });
  }

  it("each server started on demand starts while the others live", () => {
    const names = [
      "elixir_config",
      "elixir_sup",
      "erl_signal_server",
      "global_name_server",
      "kernel_sup",
    ];

    for (const nameText of names) {
      Interpreter.definePausableFunction(
        "hologram_kernel",
        `start_${nameText}`,
        0,
        pauser,
      );
    }

    try {
      const processes = names.map((nameText) =>
        Scheduler.lookupName(Type.atom(nameText)),
      );

      assert.notInclude(processes, null);
      assert.strictEqual(new Set(processes).size, names.length);

      assert.deepStrictEqual(
        names.map((nameText) => Scheduler.lookupName(Type.atom(nameText))),
        processes,
      );
    } finally {
      delete globalThis[Interpreter.moduleJsName("hologram_kernel")];
    }
  });

  describe("labels", () => {
    it("runs the function on top of the stack with the stack and the returned label", () => {
      const fun = sinon.spy(identity);

      const process = Scheduler.spawn(() => {
        state.stack.push(fun);
        return 3;
      }, [123]);

      const stack = process.stack;

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, 123);
      sinon.assert.calledOnceWithExactly(fun, stack, 3);
    });

    it("runs a block that isn't a label with the stack only", () => {
      const fun = sinon.spy(identity);
      const process = Scheduler.spawn(fun, []);
      const stack = process.stack;

      Scheduler.run();

      sinon.assert.calledOnceWithExactly(fun, stack);
    });

    it("goes on in one function at the label pushed with it, with saved numbers below", () => {
      // sum(n) = n + sum(n - 1), sum(0) = 0, where n is saved as a JS number.
      function sum(stack, label = 1) {
        switch (label) {
          case 1:
            if (x[0] === 0) {
              return stack.pop();
            }

            stack.push(x[0], sum, 2);
            x[0] = x[0] - 1;
            return sum;

          case 2:
            x[0] = stack.pop() + x[0];
            return stack.pop();
        }
      }

      const process = Scheduler.spawn(sum, [100_000]);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, 5_000_050_000);
    });

    it("pause() takes a label", () => {
      const process = Scheduler.spawn((stack) => {
        stack.push("saved", (stack, label) => {
          x[0] = [stack.pop(), label, x[0]];
          return stack.pop();
        });

        return Scheduler.pause(4);
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "waiting");

      Scheduler.resume(process, ["my value"]);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, ["saved", 4, "my value"]);
    });

    it("waitForMessage() takes a label", () => {
      const message = Type.atom("my_message");

      const process = Scheduler.spawn((stack) => {
        stack.push("saved", (stack, label) => {
          x[0] = [stack.pop(), label, Scheduler.peekMessage()];
          return stack.pop();
        });

        return Scheduler.waitForMessage(5);
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "waiting");

      Scheduler.send(process.pid, message);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, ["saved", 5, message]);
    });
  });

  describe("pause() and resume()", () => {
    it("pauses a process and continues it at the given block with the resume values", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(process.next, identity);
      assert.isNotNull(process.stack);
      assert.isNull(process.result);

      Scheduler.resume(process, ["my value"]);

      assert.strictEqual(process.status, "runnable");

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, "my value");
      assert.isNull(process.stack);
      assert.isNull(process.next);
    });

    it("runs processes that pause in turn interleaved, in FIFO order", () => {
      const log = [];

      // Logs its name, then pauses twice, logging its name and the resume value each time.
      function logger() {
        log.push(x[0]);
        state.stack.push(x[0], loggerContinuation1);
        return Scheduler.pause(state.stack.pop());
      }

      function loggerContinuation1() {
        const name = state.stack.pop();
        log.push(`${name}:${x[0]}`);
        state.stack.push(name, loggerContinuation2);
        return Scheduler.pause(state.stack.pop());
      }

      function loggerContinuation2() {
        const name = state.stack.pop();
        log.push(`${name}:${x[0]}`);
        x[0] = name;
        return state.stack.pop();
      }

      const process1 = Scheduler.spawn(logger, ["a"]);
      const process2 = Scheduler.spawn(logger, ["b"]);

      Scheduler.run();

      Scheduler.resume(process2, [1]);
      Scheduler.resume(process1, [2]);
      Scheduler.run();

      Scheduler.resume(process1, [3]);
      Scheduler.resume(process2, [4]);
      Scheduler.run();

      assert.deepStrictEqual(log, ["a", "b", "b:1", "a:2", "a:3", "b:4"]);
      assert.strictEqual(process1.status, "done");
      assert.strictEqual(process1.result, "a");
      assert.strictEqual(process2.status, "done");
      assert.strictEqual(process2.result, "b");
    });

    it("resumes with no values by default", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.run();
      Scheduler.resume(process);

      assert.deepStrictEqual(process.x, []);
    });

    it("loads a copy of the resume values", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.run();

      const values = [1];
      Scheduler.resume(process, values);
      values[0] = 2;

      Scheduler.run();

      assert.strictEqual(process.result, 1);
    });

    it("fails a process whose block throws after pausing", () => {
      const error = new Error("my error");

      function pausingThrower() {
        Scheduler.pause(identity);
        throw error;
      }

      const process = Scheduler.spawn(pausingThrower, []);

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, error);
      assert.isNull(process.next);
      assert.isNull(process.stack);
    });

    it("keeps the error of a process that resumes itself and then throws", () => {
      const error = new Error("my error");

      function resumingThrower() {
        Scheduler.pause(identity);
        Scheduler.resume(state.process, [1]);
        throw error;
      }

      const process = Scheduler.spawn(resumingThrower, []);

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, error);
      assert.isNull(process.stack);
    });

    it("pause() throws for the root process", () => {
      assertCantWait(() => Scheduler.pause(identity), "pause");

      assert.strictEqual(Scheduler.current().status, "running");
      assert.isNull(Scheduler.current().next);
    });

    it("throws when resuming a runnable process", () => {
      const process = Scheduler.spawn(identity, []);

      assert.throw(
        () => Scheduler.resume(process, []),
        HologramInterpreterError,
        "can't resume a process that is runnable, not waiting",
      );
    });

    it("throws when resuming a done process", () => {
      const process = Scheduler.spawn(identity, []);

      Scheduler.run();

      assert.throw(
        () => Scheduler.resume(process, []),
        HologramInterpreterError,
        "can't resume a process that is done, not waiting",
      );
    });

    it("throws when resuming a failed process", () => {
      const process = Scheduler.spawn(() => null, []);

      Scheduler.run();

      assert.throw(
        () => Scheduler.resume(process, []),
        HologramInterpreterError,
        "can't resume a process that is failed, not waiting",
      );
    });
  });

  describe("awaitPromise()", () => {
    const boxedValue = Type.bitstring("my value");
    const message = Type.atom("my_message");

    let error;

    beforeEach(() => {
      error = new HologramBoxedError(
        Type.atom("my_reason"),
        Type.atom("throw"),
      );
    });

    // Returns a block that waits for the promise, and goes on at the block on the stack.
    function awaiter(promise) {
      return (stack) => Scheduler.awaitPromise(promise, stack.pop());
    }

    it("goes on at the given block with the boxed value", async () => {
      const {promise, resolve} = buildDeferred();
      const process = spawnWaiting(() =>
        Scheduler.awaitPromise(promise, (stack) => {
          x[0] = [x[0], x.length];
          return stack.pop();
        }),
      );

      resolve("my value");
      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, [boxedValue, 1]);
      assert.isNull(process.awaiting);
    });

    it("goes on at the given label", async () => {
      const catcher = sinon.spy(buildCatcher());
      catcher.catches = true;

      const process = spawnWaiting(
        buildCaller(awaiter(Promise.resolve("my value")), catcher),
      );

      const stack = process.stack;
      await nextMacrotask();

      assert.deepStrictEqual(process.result, {returned: boxedValue});
      sinon.assert.calledOnceWithExactly(catcher, stack, CATCHER_LABEL);
    });

    it("throws the error of a rejected promise to the continuation that catches errors", async () => {
      const {promise, reject} = buildDeferred();
      const catcher = sinon.spy(buildCatcher());
      catcher.catches = true;

      const process = spawnWaiting(buildCaller(awaiter(promise), catcher));
      const stack = process.stack;

      reject(error);
      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);

      sinon.assert.calledOnceWithExactly(catcher, stack, CATCHER_LABEL, error);
    });

    it("pops the frame of the function that waits when the promise is rejected", async () => {
      globalThis.Hologram.config.stacktraces = true;

      try {
        let frames = null;

        const catcher = (stack, _label, thrown) => {
          frames = CallStack.snapshot();
          x[0] = thrown;
          return stack.pop();
        };

        catcher.catches = true;

        const entry = Scheduler.tracedEntry(
          buildFrame("waiting"),
          awaiter(Promise.reject(error)),
        );

        const process = spawnWaiting(buildCaller(entry, catcher));
        await nextMacrotask();

        assert.strictEqual(process.result, error);
        assert.deepStrictEqual(frames, []);
      } finally {
        globalThis.Hologram.config.stacktraces = false;
      }
    });

    it("fails the process with a boxed error nothing catches", async () => {
      const process = spawnWaiting(awaiter(Promise.reject(error)));

      await nextMacrotask();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, error);
      sinon.assert.calledOnce(consoleErrorStub);
    });

    it("throws a JS error as a Hologram.JSError to the continuation that catches errors", async () => {
      const jsError = new TypeError("my error");
      const process = spawnWaiting(
        buildCaller(awaiter(Promise.reject(jsError)), buildCatcher()),
      );

      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assertJsError(process.result.caught, "TypeError", "my error");
      assert.strictEqual(process.result.caught.originalError, jsError);
      sinon.assert.notCalled(consoleErrorStub);
    });

    it("doesn't build the report of a rejection that is caught", async () => {
      const process = spawnWaiting(
        buildCaller(
          awaiter(Promise.reject(new Error("my error"))),
          buildCatcher(),
        ),
      );

      await nextMacrotask();

      assert.isFalse(Object.hasOwn(process.result.caught, "message"));
    });

    it("gives a rejection the stacktrace of the wait", async () => {
      globalThis.Hologram.config.stacktraces = true;

      try {
        const entry = Scheduler.tracedEntry(
          buildFrame("waiting"),
          awaiter(Promise.reject(new Error("my error"))),
        );

        const process = spawnWaiting(buildCaller(entry, buildCatcher()));
        await nextMacrotask();

        assert.deepStrictEqual(
          process.result.caught.stacktrace.map((frame) => frame.function),
          ["waiting"],
        );
      } finally {
        globalThis.Hologram.config.stacktraces = false;
      }
    });

    it("throws a Hologram.JSError for a promise rejected with undefined", async () => {
      const process = spawnWaiting(
        buildCaller(awaiter(Promise.reject(undefined)), buildCatcher()),
      );

      await nextMacrotask();

      assertJsError(process.result.caught, null, "undefined");
    });

    it("throws the boxed error whose original left a callback when the promise is rejected with it", async () => {
      const jsError = new TypeError("my error");
      const passedError = JsError.wrap(jsError);

      const process = spawnWaiting(
        buildCaller(
          awaiter(Promise.reject(JsError.unwrap(passedError))),
          buildCatcher(),
        ),
      );

      await nextMacrotask();

      assert.strictEqual(process.result.caught, passedError);
    });

    it("fails the process with a JS error nothing catches, and logs the crash with it", async () => {
      const jsError = new TypeError("my error");
      const process = spawnWaiting(awaiter(Promise.reject(jsError)));

      await nextMacrotask();

      assert.strictEqual(process.status, "failed");
      assertJsError(process.error, "TypeError", "my error");

      assert.deepStrictEqual(
        process.exitReason,
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Type.tuple([process.error.value, Type.list()]),
      );

      sinon.assert.calledOnce(consoleErrorStub);
      assert.strictEqual(consoleErrorStub.firstCall.args[2], jsError);
    });

    it("fails the process with an error of the runtime, past the continuations that catch errors, and logs the crash", async () => {
      const markedError = new TypeError("my error");
      JsError.markRuntimeError(markedError);

      for (const runtimeError of [
        new HologramInterpreterError("my error"),
        markedError,
      ]) {
        consoleErrorStub.resetHistory();

        const process = spawnWaiting(
          buildCaller(awaiter(Promise.reject(runtimeError)), buildCatcher()),
        );

        await nextMacrotask();

        assert.strictEqual(process.status, "failed");
        assert.strictEqual(process.error, runtimeError);
        sinon.assert.calledOnce(consoleErrorStub);
      }
    });

    it("throws an error of the boxing to the continuation that catches errors", async () => {
      const value = {
        get key() {
          throw error;
        },
      };

      const process = spawnWaiting(
        buildCaller(awaiter(Promise.resolve(value)), buildCatcher()),
      );

      await nextMacrotask();

      assert.strictEqual(process.result.caught, error);
    });

    it("throws a JS error of the boxing as a Hologram.JSError", async () => {
      let deferring = null;

      const value = {
        get key() {
          deferring = HologramBoxedError.deferring;
          throw new TypeError("my error");
        },
      };

      const process = spawnWaiting(
        buildCaller(awaiter(Promise.resolve(value)), buildCatcher()),
      );

      await nextMacrotask();

      assertJsError(process.result.caught, "TypeError", "my error");
      assert.isFalse(deferring);
    });

    it("throws a JS error of the promise's own then() as a Hologram.JSError, while the process still runs", () => {
      let deferring = null;

      class MyPromise extends Promise {
        then() {
          deferring = HologramBoxedError.deferring;
          throw new TypeError("my error");
        }
      }

      const process = Scheduler.spawn(
        buildCaller(awaiter(new MyPromise(() => {})), buildCatcher()),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assertJsError(process.result.caught, "TypeError", "my error");
      assert.isFalse(deferring);
    });

    it("gives the continuation that catches an error of the promise's own then() its label, with its saved values on the stack", () => {
      let caught = null;

      const catcher = (stack, label, thrown) => {
        caught = {label, saved: stack.pop(), error: thrown};
        return stack.pop();
      };

      catcher.catches = true;

      class MyPromise extends Promise {
        then() {
          throw error;
        }
      }

      const process = Scheduler.spawn(
        buildCaller(awaiter(new MyPromise(() => {})), catcher, ["saved"]),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(caught, {
        label: CATCHER_LABEL,
        saved: "saved",
        error,
      });
    });

    it("takes the waiting function's frame off the call stack when the promise's own then() throws", () => {
      globalThis.Hologram.config.stacktraces = true;
      let frames = null;

      const catcher = (stack) => {
        frames = CallStack.frames().length;
        return stack.pop();
      };

      catcher.catches = true;

      class MyPromise extends Promise {
        then() {
          throw error;
        }
      }

      const entry = Scheduler.tracedEntry(
        CallStack.newFrame("my_module", "my_fun", 0),
        awaiter(new MyPromise(() => {})),
      );

      Scheduler.spawn(buildCaller(entry, catcher), []);
      Scheduler.run();

      assert.strictEqual(frames, 0);
    });

    it("goes on when the promise's own then() calls back before it returns, with what it gave first", () => {
      class MyPromise extends Promise {
        then(onResolved, onRejected) {
          onResolved("my value");
          onRejected(new Error("my error"));
        }
      }

      const process = Scheduler.spawn(
        buildCaller(awaiter(new MyPromise(() => {})), buildCatcher()),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, {returned: boxedValue});
      assert.isNull(process.awaiting);
    });

    it("throws a Hologram.JSError when the promise's own then() rejects before it returns", () => {
      class MyPromise extends Promise {
        then(_onResolved, onRejected) {
          onRejected(new TypeError("my error"));
        }
      }

      const process = Scheduler.spawn(
        buildCaller(awaiter(new MyPromise(() => {})), buildCatcher()),
        [],
      );

      Scheduler.run();

      assertJsError(process.result.caught, "TypeError", "my error");
    });

    it("goes on with what the promise's own then() gave first when it throws afterwards", () => {
      class MyPromise extends Promise {
        then(onResolved) {
          onResolved("my value");
          throw new Error("my error");
        }
      }

      const process = Scheduler.spawn(
        buildCaller(awaiter(new MyPromise(() => {})), buildCatcher()),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, {returned: boxedValue});
      assert.isNull(process.awaiting);
    });

    it("throws the rejection reason when the promise's own then() rejects and throws afterwards", () => {
      class MyPromise extends Promise {
        then(_onResolved, onRejected) {
          onRejected(new TypeError("my reason"));
          throw new Error("my error");
        }
      }

      const process = Scheduler.spawn(
        buildCaller(awaiter(new MyPromise(() => {})), buildCatcher()),
        [],
      );

      Scheduler.run();

      assertJsError(process.result.caught, "TypeError", "my reason");
    });

    it("fails the process with an error of the runtime that the promise's own then() throws after it called back", () => {
      const runtimeError = new HologramInterpreterError("my error");

      class MyPromise extends Promise {
        then(onResolved) {
          onResolved("my value");
          throw runtimeError;
        }
      }

      const process = Scheduler.spawn(
        buildCaller(awaiter(new MyPromise(() => {})), buildCatcher()),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, runtimeError);
    });

    it("does nothing when the promise settles after the process was killed", async () => {
      for (const settle of ["resolve", "reject"]) {
        const deferred = buildDeferred();
        const next = sinon.spy();
        const process = spawnWaiting(() =>
          Scheduler.awaitPromise(deferred.promise, next),
        );

        Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("kill"), "exit");

        assert.isNull(process.awaiting);

        deferred[settle](error);
        await nextMacrotask();

        assert.strictEqual(process.status, "exited");
        sinon.assert.notCalled(next);
      }
    });

    it("does nothing when the promise settles after a reset", async () => {
      const {promise, resolve} = buildDeferred();
      const next = sinon.spy();
      const process = spawnWaiting(() => Scheduler.awaitPromise(promise, next));

      Scheduler.reset();
      resolve(1);
      await nextMacrotask();

      assert.strictEqual(process.status, "waiting");
      sinon.assert.notCalled(next);
    });

    it("isn't woken by a message, which is there afterwards", async () => {
      const {promise, resolve} = buildDeferred();
      const process = spawnWaiting(() =>
        Scheduler.awaitPromise(promise, () => receiver(() => true)),
      );

      Scheduler.send(process.pid, message);
      await nextMacrotask();

      assert.strictEqual(process.status, "waiting");

      resolve(1);
      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, message);
    });

    it("isn't woken by the promise of an earlier wait that was ended", async () => {
      const first = buildDeferred();
      const second = buildDeferred();
      const afterFirst = sinon.spy(() =>
        Scheduler.awaitPromise(second.promise, identity),
      );

      const process = spawnWaiting(() =>
        Scheduler.awaitPromise(first.promise, afterFirst),
      );

      Scheduler.resume(process);
      Scheduler.run();

      first.resolve("late");
      await nextMacrotask();

      assert.strictEqual(process.status, "waiting");
      sinon.assert.calledOnce(afterFirst);

      second.resolve("my value");
      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, boxedValue);
      sinon.assert.calledOnce(afterFirst);
    });

    it("isn't woken from a receive by the promise of an earlier wait that was ended", async () => {
      const {promise, resolve} = buildDeferred();
      const afterWait = sinon.spy(() => receiver(() => true));
      const process = spawnWaiting(() =>
        Scheduler.awaitPromise(promise, afterWait),
      );

      Scheduler.resume(process);
      Scheduler.run();

      resolve("late");
      await nextMacrotask();

      assert.strictEqual(process.status, "waiting");
      sinon.assert.calledOnce(afterWait);

      Scheduler.send(process.pid, message);
      await nextMacrotask();

      assert.strictEqual(process.result, message);
    });

    it("lets another process run meanwhile", async () => {
      const {promise, resolve} = buildDeferred();
      const process = spawnWaiting(awaiter(promise));
      const other = Scheduler.spawn(identity, [123]);

      await nextMacrotask();

      assert.strictEqual(other.status, "done");
      assert.strictEqual(process.status, "waiting");

      resolve(1);
      await nextMacrotask();

      assert.strictEqual(process.status, "done");
    });

    it("goes on as the same process, with its dictionary", async () => {
      const key = Type.atom("my_key");
      let seen = null;

      const process = spawnWaiting(() => {
        ProcessDictionary.put(key, 1);

        return Scheduler.awaitPromise(Promise.resolve(1), (stack) => {
          seen = [Scheduler.current(), ProcessDictionary.get(key)];
          return stack.pop();
        });
      });

      await nextMacrotask();

      assert.strictEqual(seen[0], process);
      assert.strictEqual(seen[1], 1);
    });

    it("works in a process made by start()", async () => {
      const promise = Scheduler.start(
        pausable(awaiter(Promise.resolve("my value"))),
        [],
      );

      assert.deepStrictEqual(await promise, boxedValue);
    });

    it("throws for something that isn't a promise while the process still runs", () => {
      let status = null;

      const process = Scheduler.spawn((stack) => {
        assertJsError(
          thrownBy(() => Scheduler.awaitPromise(null, identity)),
          "TypeError",
        );

        status = [state.process.status, state.process.awaiting];
        return stack.pop();
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(status, ["running", null]);
      assert.strictEqual(process.status, "done");
    });

    it("throws in the root process", () => {
      assertCantWait(
        () => Scheduler.awaitPromise(Promise.resolve(1), identity),
        "wait for a promise",
      );

      assert.isNull(Scheduler.current().awaiting);
    });

    it("throws in a call from JS, with the process unchanged", () => {
      const process = Scheduler.spawn((stack) => {
        assertCantWait(
          () => Scheduler.callEntry(awaiter(Promise.resolve(1)), []),
          "wait for a promise",
        );

        assert.strictEqual(state.process.status, "running");
        assert.isNull(state.process.awaiting);

        return stack.pop();
      }, []);

      Scheduler.run();

      assert.isNull(process.error);
      assert.strictEqual(process.status, "done");
    });
  });

  describe("awaitTerm()", () => {
    it("goes on at the given block with the term as it is", async () => {
      const term = Type.tuple([Type.integer(1)]);

      const process = spawnWaiting((stack) =>
        Scheduler.awaitTerm(Promise.resolve(term), stack.pop()),
      );

      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, term);
    });

    it("throws the error of a rejected promise to the continuation that catches errors", async () => {
      const error = new HologramBoxedError(Type.atom("my_reason"));

      const process = spawnWaiting(
        buildCaller(
          (stack) => Scheduler.awaitTerm(Promise.reject(error), stack.pop()),
          buildCatcher(),
        ),
      );

      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);
    });

    it("throws in the root process", () => {
      assertCantWait(
        () => Scheduler.awaitTerm(Promise.resolve(Type.nil()), identity),
        "wait for a promise",
      );
    });
  });

  describe("awaitTask()", () => {
    const error = new HologramBoxedError(Type.atom("my_error"));

    const noResultMessage =
      "the task has no result to wait for: it was awaited already, " +
      "or it was started before the page was reloaded";

    beforeEach(() => {
      globalThis.Elixir_Task = {...Elixir_Task};
      ERTS.promiseRegistry.clear();
    });

    afterEach(() => {
      delete globalThis.Elixir_Task;
    });

    // Starts a call of Task.await/1 with the task, in a process of its own.
    const startAwait = (task, continuation = buildCatcher()) =>
      Scheduler.start(
        pausable(
          buildCaller(() => {
            x[0] = task;
            return Scheduler.awaitTask;
          }, continuation),
        ),
        [],
      );

    it("is the entry block of Task.await/1", () => {
      assert.strictEqual(
        Scheduler.applyEntry(
          Type.alias("Task"),
          Type.atom("await"),
          Type.list([ERTS.registerPromise(Promise.resolve(1))]),
        ),
        Scheduler.awaitTask,
      );
    });

    it("gives the boxed value of the task's promise", async () => {
      const result = startAwait(ERTS.registerPromise(Promise.resolve(42)));

      assert.instanceOf(result, Promise);
      assert.deepStrictEqual(await result, {returned: Type.integer(42)});
    });

    it("throws what the promise is rejected with to the caller", async () => {
      const {caught} = await startAwait(
        ERTS.registerPromise(Promise.reject(error)),
      );

      assert.strictEqual(caught, error);
    });

    // Client-only, like the promise registry.
    it("awaits a task that was held through a garbage collection", async () => {
      const task = ERTS.registerPromise(Promise.resolve(42));
      await collectGarbage();

      assert.deepStrictEqual(await startAwait(task), {
        returned: Type.integer(42),
      });
    });

    it("raises at once for a task that was awaited already", async () => {
      const task = ERTS.registerPromise(Promise.resolve(42));
      await startAwait(task);

      const {caught} = startAwait(task);

      assertBoxedError(
        () => {
          throw caught;
        },
        "ArgumentError",
        noResultMessage,
      );
    });

    it("raises at once for a task whose promise another page load had", () => {
      const task = ERTS.registerPromise(Promise.resolve(42));
      ERTS.promiseRegistry.clear();

      const {caught} = startAwait(task);

      assertBoxedError(
        () => {
          throw caught;
        },
        "ArgumentError",
        noResultMessage,
      );
    });

    it("raises at once for a task made in Elixir", () => {
      const mfa = Type.tuple([
        Type.atom("erlang"),
        Type.atom("apply"),
        Type.integer(2),
      ]);

      const task = Type.taskStruct(mfa, ERTS.INIT_PID, ERTS.uniqueReference());

      const {caught} = startAwait(task);

      assertBoxedError(
        () => {
          throw caught;
        },
        "ArgumentError",
        "in the browser, Task.await/1 works only on tasks returned by JS calls for now, " +
          "not on tasks made in Elixir, like with Task.async/1",
      );
    });

    it("raises like the port for a term that isn't a task", () => {
      const {caught} = startAwait(Type.integer(123));

      assertBoxedError(
        () => {
          throw caught;
        },
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Task.await/2", [
          Type.integer(123),
          Type.integer(5000),
        ]),
      );
    });

    it("raises in code that can't pause, and the task can still be awaited", async () => {
      const task = ERTS.registerPromise(Promise.resolve(42));

      assertCantWait(
        () => Scheduler.callEntry(Scheduler.awaitTask, [task]),
        "await a task with Task.await/1",
      );

      assert.deepStrictEqual(await startAwait(task), {
        returned: Type.integer(42),
      });
    });
  });

  describe("noParensRemote()", () => {
    const module = Type.alias("Hologram.Test.NoParensRemote");
    const moduleName = "Elixir_Hologram_Test_NoParensRemote";

    beforeEach(() => {
      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;
      delete globalThis[moduleName];
    });

    // Starts a call of :elixir_erl_pass.no_parens_remote/2 in a process of its own.
    const startCall = (left, right) =>
      Scheduler.start(
        pausable(
          buildCaller(() => {
            x[0] = left;
            x[1] = right;
            return Scheduler.noParensRemote;
          }, buildCatcher()),
        ),
        [],
      );

    const okTuple = (value) => Type.tuple([Type.atom("ok"), value]);

    it("is the entry block of :elixir_erl_pass.no_parens_remote/2", () => {
      assert.strictEqual(
        Scheduler.applyEntry(
          Type.atom("elixir_erl_pass"),
          Type.atom("no_parens_remote"),
          Type.list([module, Type.atom("my_fun")]),
        ),
        Scheduler.noParensRemote,
      );
    });

    it("waits for a function that waits, with its frame above the caller's", async () => {
      let frames;

      globalThis[moduleName] = {
        "my_fun/0": pausable((stack) => {
          frames = CallStack.frames().map((frame) => frame.function);

          return Scheduler.awaitPromise(Promise.resolve(42), stack.pop());
        }),
      };

      const result = startCall(module, Type.atom("my_fun"));

      assert.instanceOf(result, Promise);
      assert.deepStrictEqual(await result, {
        returned: okTuple(Type.integer(42)),
      });
      assert.deepStrictEqual(frames, ["no_parens_remote"]);
      assert.deepStrictEqual(CallStack.frames(), []);
    });

    it("gives the port's result for a term that isn't a module", () => {
      const left = Type.map([[Type.atom("a"), Type.integer(1)]]);

      assert.deepStrictEqual(startCall(left, Type.atom("b")), {
        returned: Erlang_Elixir_Erl_Pass["no_parens_remote/2"](
          left,
          Type.atom("b"),
        ),
      });
    });
  });

  describe("undefinedFunction() and undefinedLambda()", () => {
    const module = Type.atom("aaa_bbb");
    const integer = Type.integer(1);
    const args = Type.list([integer]);
    let seenArgs;

    // Starts a call of the block, with the args, in a process of its own.
    const startCall = (block, ...blockArgs) =>
      Scheduler.start(
        pausable(
          buildCaller(() => {
            // An error handler of the process's own, which the blocks never ask.
            Scheduler.current().flags = new Map([
              ["error_handler", Type.atom("aaa_handler")],
            ]);

            blockArgs.forEach((arg, index) => {
              x[index] = arg;
            });

            return block;
          }, buildCatcher()),
        ),
        [],
      );

    const buildFun = (lambda) =>
      Type.compiledFunction(
        module,
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [],
        lambda,
      );

    // Defines a function that waits for a promise of 42, and records the args it's called with.
    const defineWaiting = (functionName, arity, isExported = true) =>
      Interpreter.definePausableFunction(
        "aaa_bbb",
        functionName,
        arity,
        () => {
          seenArgs = x.slice(0, arity);

          return Scheduler.awaitPromise(Promise.resolve(42), state.stack.pop());
        },
        isExported,
      );

    function defineHandler(exports) {
      defineWaiting("$handle_undefined_function", 2);

      Interpreter.defineUndefinedFunctionHandler("aaa_bbb", [
        "$handle_undefined_function/2",
        ...exports,
      ]);
    }

    function assertUndef({caught}) {
      assert.instanceOf(caught, HologramBoxedError);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("undef"));
    }

    beforeEach(() => {
      for (const functionName of ["undefined_function", "undefined_lambda"]) {
        Interpreter.defineErlangFunction("aaa_handler", functionName, 3, () =>
          Type.atom("asked"),
        );
      }
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
      delete globalThis.Erlang_Aaa_Handler;
      Scheduler.reset();
    });

    it("waits for an exported function that waits", async () => {
      defineWaiting("my_fun", 1);

      const result = startCall(
        Scheduler.undefinedFunction,
        module,
        Type.atom("my_fun"),
        args,
      );

      assert.instanceOf(result, Promise);
      assert.deepStrictEqual(await result, {returned: Type.integer(42)});
      assert.deepStrictEqual(seenArgs, [integer]);
    });

    it("waits for the module's handler", async () => {
      const name = Type.atom("missing");
      defineHandler([]);

      const result = startCall(Scheduler.undefinedFunction, module, name, args);

      assert.instanceOf(result, Promise);
      assert.deepStrictEqual(await result, {returned: Type.integer(42)});
      assert.deepStrictEqual(seenArgs, [name, args]);
    });

    it("calls a function that can't pause", () => {
      Interpreter.defineErlangFunction("aaa_bbb", "plain", 1, (term) => term);

      assert.deepStrictEqual(
        startCall(
          Scheduler.undefinedFunction,
          module,
          Type.atom("plain"),
          args,
        ),
        {returned: integer},
      );
    });

    it("raises undef for a function that exists only on the server", () => {
      defineHandler(["on_server/1"]);

      assertUndef(
        startCall(
          Scheduler.undefinedFunction,
          module,
          Type.atom("on_server"),
          args,
        ),
      );
    });

    it("raises undef for a function of a missing module", () => {
      assertUndef(
        startCall(
          Scheduler.undefinedFunction,
          Type.atom("aaa_missing"),
          Type.atom("my_fun"),
          args,
        ),
      );
    });

    it("raises like the port for args that aren't valid", () => {
      Interpreter.maybeInitModuleProxy("aaa_bbb", "Erlang_Aaa_Bbb", "erlang");

      for (const [badArgs, errorType] of [
        [[integer, Type.atom("my_fun"), args], "FunctionClauseError"],
        [[module, integer, args], "ArgumentError"],
        [[module, Type.atom("my_fun"), integer], "ArgumentError"],
      ]) {
        const {caught} = startCall(Scheduler.undefinedFunction, ...badArgs);

        assert.instanceOf(caught, HologramBoxedError);
        assert.include(Interpreter.inspect(caught.struct), errorType);
      }
    });

    it("waits for a fun that waits", async () => {
      const fun = buildFun(defineWaiting("local", 1, false));
      defineWaiting("my_fun", 1);

      const result = startCall(Scheduler.undefinedLambda, module, fun, args);

      assert.instanceOf(result, Promise);
      assert.deepStrictEqual(await result, {returned: Type.integer(42)});
      assert.deepStrictEqual(seenArgs, [integer]);
    });

    it("waits for a captured function that waits", async () => {
      defineWaiting("my_fun", 1);

      const fun = Interpreter.buildFunctionCapture(
        module,
        Type.atom("my_fun"),
        1,
      );

      const result = startCall(Scheduler.undefinedLambda, module, fun, args);

      assert.instanceOf(result, Promise);
      assert.deepStrictEqual(await result, {returned: Type.integer(42)});
      assert.deepStrictEqual(seenArgs, [integer]);
    });

    it("asks the process's error handler about a captured function that's missing", () => {
      defineWaiting("my_fun", 1);

      const fun = Interpreter.buildFunctionCapture(
        module,
        Type.atom("missing"),
        1,
      );

      assert.deepStrictEqual(
        startCall(Scheduler.undefinedLambda, module, fun, args),
        {returned: Type.atom("asked")},
      );
    });

    it("calls a fun that can't pause", () => {
      const fun = buildFun((term) => term);
      defineWaiting("my_fun", 1);

      assert.deepStrictEqual(
        startCall(Scheduler.undefinedLambda, module, fun, args),
        {returned: integer},
      );
    });

    it("raises undef for a fun whose code isn't on the page", () => {
      const fun = buildFun(Interpreter.PENDING_LAMBDA);
      defineWaiting("my_fun", 1);

      assertUndef(startCall(Scheduler.undefinedLambda, module, fun, args));
    });

    it("raises undef for a fun of a missing module", () => {
      const fun = buildFun(defineWaiting("local", 1, false));

      assertUndef(
        startCall(
          Scheduler.undefinedLambda,
          Type.atom("aaa_missing"),
          fun,
          args,
        ),
      );
    });
  });

  describe("the entry blocks of the ports that return a WaitingCall", () => {
    const term = Type.atom("my_term");
    const device = Type.atom("my_device");
    const opts = Type.keywordList();

    const blocks = [
      ["inspect1", "IO", "inspect", [term], "IO.inspect/3"],
      ["inspect2", "IO", "inspect", [term, opts], "IO.inspect/3"],
      ["inspect3", "IO", "inspect", [device, term, opts], "IO.inspect/3"],
      ["warn1", "IO", "warn", [term], "IO.warn/2"],
      ["warn2", "IO", "warn", [term, opts], "IO.warn/2"],
      ["warnOnce", "IO", "warn_once", [term, term, term], "IO.warn_once/3"],
      [
        "inspectAtom",
        "Macro",
        "inspect_atom",
        [term, term, opts],
        "Macro.inspect_atom/3",
      ],
      [
        "normalizeError",
        "ErlangError",
        "normalize",
        [term, opts],
        "ErlangError.normalize/2",
      ],
      [
        "verifyModules",
        "Module.ParallelChecker",
        "verify",
        [term],
        "Module.ParallelChecker.verify/1",
      ],
    ];

    const ports = {
      Elixir_ErlangError,
      Elixir_IO,
      Elixir_Macro,
      Elixir_Module_ParallelChecker,
    };

    let originalModules;

    beforeEach(() => {
      originalModules = Object.keys(ports).map((name) => [
        name,
        globalThis[name],
      ]);

      for (const [name, module] of Object.entries(ports)) {
        globalThis[name] = {...module};
      }

      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      for (const [name, module] of originalModules) {
        if (module === undefined) {
          delete globalThis[name];
        } else {
          globalThis[name] = module;
        }
      }

      globalThis.Hologram.config.stacktraces = false;
    });

    // Starts the block with the args in a process of its own, with a caller that catches errors.
    const startBlock = (blockName, args) =>
      Scheduler.start(
        pausable(
          buildCaller(() => {
            args.forEach((arg, index) => (x[index] = arg));
            return Scheduler[blockName];
          }, buildCatcher()),
        ),
        [],
      );

    const frameNames = () =>
      CallStack.frames().map(
        (frame) => `${frame.module}.${frame.function}/${frame.arityOrArgs}`,
      );

    // A call that waits for the promise, and logs the frames when it starts.
    const buildWaitingCall = (value, frames, finish, recover) =>
      new WaitingCall(
        (scheduler) => {
          frames.push(frameNames());
          return scheduler.awaitPromise(
            Promise.resolve(value),
            state.stack.pop(),
          );
        },
        finish,
        recover,
      );

    for (const [
      blockName,
      moduleName,
      functionName,
      args,
      waitFrame,
    ] of blocks) {
      const key = `${functionName}/${args.length}`;
      const stubPort = () =>
        sinon.stub(
          globalThis[`Elixir_${moduleName.replaceAll(".", "_")}`],
          key,
        );

      it(`${blockName} is the entry block of ${moduleName}.${key}`, () => {
        assert.strictEqual(
          Scheduler.applyEntry(
            Type.alias(moduleName),
            Type.atom(functionName),
            Type.list(args),
          ),
          Scheduler[blockName],
        );

        assert.deepStrictEqual(x.slice(0, args.length), args);
      });

      it(`${blockName} gives the port true after its args, and returns its plain result`, () => {
        const port = stubPort().returns(term);

        assert.deepStrictEqual(startBlock(blockName, args), {returned: term});
        sinon.assert.calledOnceWithExactly(port, ...args, true);
      });

      it(`${blockName} gives the port false in code that can't pause`, () => {
        const port = stubPort().returns(term);

        assert.strictEqual(
          Scheduler.callEntry(Scheduler[blockName], args),
          term,
        );

        sinon.assert.calledOnceWithExactly(port, ...args, false);
      });

      it(`${blockName} waits for the call of a WaitingCall, then for the one its finish gives`, async () => {
        const frames = [];

        const second = buildWaitingCall(2, frames, (result) => {
          frames.push(frameNames());
          return Type.tuple([term, result]);
        });

        const finish = sinon.stub().returns(second);

        stubPort().returns(buildWaitingCall(1, frames, finish));

        const result = startBlock(blockName, args);

        assert.instanceOf(result, Promise);

        assert.deepStrictEqual(await result, {
          returned: Type.tuple([term, Type.integer(2)]),
        });

        sinon.assert.calledOnceWithExactly(finish, Type.integer(1));
        assert.deepStrictEqual(frames, Array(3).fill([waitFrame]));
        assert.deepStrictEqual(CallStack.frames(), []);
      });
    }

    it("makes the call of a WaitingCall without a finish as a tail call", async () => {
      const frames = [];
      const tailCall = buildWaitingCall(2, frames);

      sinon
        .stub(globalThis.Elixir_IO, "warn_once/3")
        .returns(buildWaitingCall(1, frames, () => tailCall));

      assert.deepStrictEqual(await startBlock("warnOnce", [term, term, term]), {
        returned: Type.integer(2),
      });

      assert.deepStrictEqual(frames, [["IO.warn_once/3"], []]);
      assert.deepStrictEqual(CallStack.frames(), []);
    });

    it("gives an error of the finish to the caller, with no frame left", async () => {
      const error = new HologramBoxedError(Type.atom("my_error"));

      const waitingCall = buildWaitingCall(1, [], () => {
        throw error;
      });

      sinon.stub(globalThis.Elixir_IO, "inspect/1").returns(waitingCall);

      assert.deepStrictEqual(await startBlock("inspect1", [term]), {
        caught: error,
      });

      assert.deepStrictEqual(CallStack.frames(), []);
    });

    describe("waitingStep()", () => {
      const stepFrame = {
        ...buildFrame("my_step"),
        module: "MyModule",
        moduleIsAtom: false,
        arityOrArgs: 3,
      };

      const stepFrames = ["IO.inspect/3", "MyModule.my_step/3"];

      const startStep = (callable, finish) => {
        sinon
          .stub(globalThis.Elixir_IO, "inspect/1")
          .returns(
            new WaitingCall(
              (scheduler) => scheduler.waitingStep(stepFrame, callable),
              finish,
            ),
          );

        return startBlock("inspect1", [term]);
      };

      it("runs the step with its frame, and the finish without it", () => {
        const frames = [];

        const result = startStep(
          () => {
            frames.push(frameNames());
            return 1;
          },
          (stepResult) => {
            frames.push(frameNames());
            return Type.integer(stepResult + 1);
          },
        );

        assert.deepStrictEqual(result, {returned: Type.integer(2)});
        assert.deepStrictEqual(frames, [stepFrames, ["IO.inspect/3"]]);
        assert.deepStrictEqual(CallStack.frames(), []);
      });

      it("waits for the WaitingCall the step returns, with its frame", async () => {
        const frames = [];

        const result = startStep(
          () =>
            buildWaitingCall(1, frames, (value) => {
              frames.push(frameNames());
              return value;
            }),
          (value) => {
            frames.push(frameNames());
            return value;
          },
        );

        assert.instanceOf(result, Promise);
        assert.deepStrictEqual(await result, {returned: Type.integer(1)});

        assert.deepStrictEqual(frames, [
          stepFrames,
          stepFrames,
          ["IO.inspect/3"],
        ]);

        assert.deepStrictEqual(CallStack.frames(), []);
      });

      it("gives an error of the step to the caller, with no frame left", () => {
        const error = new HologramBoxedError(Type.atom("my_error"));
        const finish = sinon.stub();

        const result = startStep(() => {
          throw error;
        }, finish);

        assert.deepStrictEqual(result, {caught: error});
        sinon.assert.notCalled(finish);
        assert.deepStrictEqual(CallStack.frames(), []);
      });
    });

    it("catchLevel() leaves out the runtime's function that settles a WaitingCall", async () => {
      const levels = [];

      const logLevel = () =>
        levels.push(Scheduler.catchLevel(Scheduler.current()));

      const waitingCall = new WaitingCall(
        (scheduler) => {
          logLevel();

          return scheduler.awaitPromise(Promise.resolve(1), (stack) => {
            logLevel();
            return stack.pop();
          });
        },
        () => term,
        () => term,
      );

      sinon.stub(globalThis.Elixir_IO, "inspect/1").returns(waitingCall);

      assert.deepStrictEqual(await startBlock("inspect1", [term]), {
        returned: term,
      });

      // The one that counts is the block's caller
      assert.deepStrictEqual(levels, [1, 1]);
    });

    describe("a WaitingCall with a recover", () => {
      const error = new HologramBoxedError(Type.atom("my_error"));

      const startWith = (waitingCall) => {
        sinon.stub(globalThis.Elixir_IO, "inspect/1").returns(waitingCall);
        return startBlock("inspect1", [term]);
      };

      // Makes a call that throws, before it waits or after that.
      const buildFailingCall = (waits, finish, recover) =>
        new WaitingCall(
          (scheduler) => {
            if (!waits) throw error;

            return scheduler.awaitPromise(
              Promise.resolve(1),
              buildThrower(error),
            );
          },
          finish,
          recover,
        );

      for (const waits of [false, true]) {
        const when = waits ? "after it waited" : "at once";

        it(`gives it the error of a call that throws ${when}, with the port's frame in place`, async () => {
          let frames;
          const finish = sinon.stub();

          const recover = sinon.fake(() => {
            frames = frameNames();
            return term;
          });

          assert.deepStrictEqual(
            await startWith(buildFailingCall(waits, finish, recover)),
            {returned: term},
          );

          sinon.assert.calledOnceWithExactly(recover, error);
          sinon.assert.notCalled(finish);
          assert.deepStrictEqual(frames, ["IO.inspect/3"]);
          assert.deepStrictEqual(CallStack.frames(), []);
        });
      }

      it("gives an error it throws again to the caller", async () => {
        const recover = (thrown) => {
          throw thrown;
        };

        assert.deepStrictEqual(
          await startWith(buildFailingCall(true, sinon.stub(), recover)),
          {caught: error},
        );

        assert.deepStrictEqual(CallStack.frames(), []);
      });

      it("makes the call of a WaitingCall it returns", async () => {
        const next = buildWaitingCall(2, [], (result) => result);

        assert.deepStrictEqual(
          await startWith(buildFailingCall(true, sinon.stub(), () => next)),
          {returned: Type.integer(2)},
        );
      });

      it("isn't given the result of the call or an error of the finish", async () => {
        const recover = sinon.stub();

        const waitingCall = buildWaitingCall(
          1,
          [],
          (result) => {
            throw new HologramBoxedError(result);
          },
          recover,
        );

        const {caught} = await startWith(waitingCall);

        assertRaisedReason(() => {
          throw caught;
        }, Type.integer(1));

        sinon.assert.notCalled(recover);
        assert.deepStrictEqual(CallStack.frames(), []);
      });
    });
  });

  describe("the ports whose callbacks can wait", () => {
    const moduleName = "Elixir_Hologram_Test_WaitingPorts";
    const module = Type.alias("Hologram.Test.WaitingPorts");
    const text = (value) => Type.bitstring(value);
    const boxedError = (reason, kind = "error") =>
      new HologramBoxedError(Type.atom(reason), Type.atom(kind));

    let originalErlangError;

    // What the callback does: it gives the outcome, or throws it when it's an error.
    const settle = (outcome) => {
      if (outcome instanceof HologramBoxedError) throw outcome;
      return outcome;
    };

    // Defines the callback as my_callback/0 and my_callback/2, with an outcome it gives after a wait or
    // at once.
    const defineCallback = (waits, outcome) => {
      const plain = sinon.fake(() => settle(outcome));

      if (waits) {
        plain.entry = () =>
          Scheduler.awaitPromise(Promise.resolve(1), (stack) => {
            x[0] = settle(outcome);
            return stack.pop();
          });
      }

      globalThis[moduleName] = {
        __exports__: new Set(["my_callback/0", "my_callback/2"]),
        "my_callback/0": plain,
        "my_callback/2": plain,
      };
    };

    const inspectAtomArgs = () => [
      Type.atom("literal"),
      Type.atom("a b"),
      Type.keywordList([
        [
          Type.atom("escape"),
          Interpreter.buildFunctionCapture(module, Type.atom("my_callback"), 2),
        ],
      ]),
    ];

    const normalizeArgs = () => [
      Type.atom("my_reason"),
      Type.list([
        Type.tuple([
          Type.atom("my_module"),
          Type.atom("my_fun"),
          Type.integer(1),
          Type.keywordList([
            [
              Type.atom("error_info"),
              Type.map([
                [Type.atom("function"), Type.atom("my_callback")],
                [Type.atom("module"), module],
              ]),
            ],
          ]),
        ]),
      ]),
    ];

    const erlangError = (reason) =>
      Type.struct("ErlangError", [
        [Type.atom("__exception__"), Type.boolean(true)],
        [Type.atom("original"), Type.atom("my_reason")],
        [Type.atom("reason"), reason],
      ]);

    const cases = [
      {
        args: inspectAtomArgs,
        blockName: "inspectAtom",
        callbackResult: text("A"),
        frames: ["inspect_atom"],
        mfa: ["Macro", "inspect_atom"],
        result: text(':"A"'),
      },
      {
        args: normalizeArgs,
        blockName: "normalizeError",
        callbackResult: Type.map([[Type.integer(1), text("one")]]),
        frames: ["normalize", "error_info"],
        mfa: ["ErlangError", "normalize"],
        result: erlangError(text(":\n\n  * 1st argument: one\n")),
      },
      {
        args: () => [
          Interpreter.buildFunctionCapture(module, Type.atom("my_callback"), 0),
        ],
        blockName: "verifyModules",
        callbackResult: text("A"),
        frames: ["verify"],
        mfa: ["Module.ParallelChecker", "verify"],
        result: text("A"),
      },
    ];

    const loadArgs = (args) => args.forEach((arg, index) => (x[index] = arg));

    // Each calls the port from a block, as compiled code does.
    const calls = {
      "a non-tail call": ({args, blockName}) =>
        buildCaller(() => {
          loadArgs(args());
          return Scheduler[blockName];
        }, buildCatcher()),
      "a tail call": ({args, blockName}) =>
        buildCaller(
          Scheduler.tracedEntry(buildFrame("tail_caller"), () => {
            loadArgs(args());
            Scheduler.dropFrame();
            return Scheduler[blockName];
          }),
          buildCatcher(),
        ),
      "Scheduler.apply()": ({args, mfa: [aliasStr, functionName]}) =>
        buildCaller(
          () =>
            Scheduler.apply(
              Type.alias(aliasStr),
              Type.atom(functionName),
              Type.list(args()),
            ),
          buildCatcher(),
        ),
    };

    const start = (portCase, call = "a non-tail call") =>
      Scheduler.start(pausable(calls[call](portCase)), []);

    beforeEach(() => {
      originalErlangError = globalThis.Elixir_ErlangError;
      globalThis.Elixir_ErlangError = Elixir_ErlangError;
      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      if (originalErlangError === undefined) {
        delete globalThis.Elixir_ErlangError;
      } else {
        globalThis.Elixir_ErlangError = originalErlangError;
      }

      delete globalThis[moduleName];
      globalThis.Hologram.config.stacktraces = false;
    });

    for (const portCase of cases) {
      const {args, blockName, callbackResult, result} = portCase;

      describe(blockName, () => {
        for (const call of Object.keys(calls)) {
          it(`waits for a callback that waits, in ${call}`, async () => {
            let frames;
            defineCallback(true, callbackResult);

            const {entry} = globalThis[moduleName]["my_callback/2"];

            globalThis[moduleName]["my_callback/2"].entry = (stack) => {
              frames = CallStack.frames().map((frame) => frame.function);
              return entry(stack);
            };

            const promise = start(portCase, call);
            assert.instanceOf(promise, Promise);

            assert.deepStrictEqual(await promise, {returned: result});
            assert.deepStrictEqual(frames, portCase.frames);
            assert.deepStrictEqual(CallStack.frames(), []);
          });

          it(`gives the same for a callback that doesn't wait, in ${call}`, () => {
            defineCallback(false, callbackResult);

            assert.deepStrictEqual(start(portCase, call), {returned: result});
            assert.deepStrictEqual(CallStack.frames(), []);
          });
        }

        it("makes a plain call from JS, which can't wait", () => {
          defineCallback(false, callbackResult);

          assert.deepStrictEqual(
            Scheduler.callEntry(Scheduler[blockName], args()),
            result,
          );
        });

        for (const waits of [false, true]) {
          for (const kind of ["throw", "exit"]) {
            it(`gives the caller a callback's ${kind}, ${waits ? "after a wait" : "at once"}`, async () => {
              const error = boxedError("my_value", kind);
              defineCallback(waits, error);

              const {caught} = await start(portCase);

              assert.strictEqual(caught, error);
              assert.deepStrictEqual(CallStack.frames(), []);
              assert.isFalse(HologramBoxedError.deferring);
            });
          }
        }
      });
    }

    it("inspectAtom called from JS raises for a callback that waits", () => {
      const args = [
        Type.atom("literal"),
        Type.atom("a b"),
        Type.keywordList([
          [Type.atom("escape"), waitingFunFixture(["name", "char"])],
        ]),
      ];

      assertCallbackCantWaitError(
        () => Scheduler.callEntry(Scheduler.inspectAtom, args),
        "Macro.inspect_atom/3",
      );
    });

    it("verifyModules called from JS raises for a function that waits", () => {
      assertCallbackCantWaitError(() =>
        Scheduler.callEntry(Scheduler.verifyModules, [waitingFunFixture([])]),
      );
    });

    it("normalizeError called from JS leaves out the details of a callback that waits", () => {
      const waitingFun = waitingFunFixture(["reason", "stacktrace"]);

      const callback = sinon.fake((...args) =>
        Interpreter.callAnonymousFunction(waitingFun, args),
      );

      globalThis[moduleName] = {
        __exports__: new Set(["my_callback/2"]),
        "my_callback/2": callback,
      };

      assert.deepStrictEqual(
        Scheduler.callEntry(Scheduler.normalizeError, normalizeArgs()),
        erlangError(Type.nil()),
      );

      sinon.assert.calledOnce(callback);
    });

    for (const waits of [false, true]) {
      const when = waits ? "after a wait" : "at once";

      it(`inspectAtom gives the caller an error the callback raises ${when}`, async () => {
        const error = boxedError("my_error");
        defineCallback(waits, error);

        const {caught} = await start(cases[0]);

        assert.strictEqual(caught, error);
      });

      it(`verifyModules gives the caller an error the function raises ${when}`, async () => {
        const error = boxedError("my_error");
        defineCallback(waits, error);

        const {caught} = await start(cases[2]);

        assert.strictEqual(caught, error);
        assert.deepStrictEqual(CallStack.frames(), []);
      });

      it(`normalizeError leaves the details out for an error the formatter raises ${when}`, async () => {
        defineCallback(waits, boxedError("my_error"));

        assert.deepStrictEqual(await start(cases[1]), {
          returned: erlangError(Type.nil()),
        });

        assert.deepStrictEqual(CallStack.frames(), []);
      });

      it(`normalizeError gives the caller the error of a result that isn't a map, given ${when}`, async () => {
        defineCallback(waits, Type.list());

        const {caught} = await start(cases[1]);

        assertRaisedReason(
          () => {
            throw caught;
          },
          Type.tuple([Type.atom("badmap"), Type.list()]),
        );

        assert.deepStrictEqual(CallStack.frames(), []);
      });
    }

    it("inspectAtom gives the caller the error of an escape option that isn't a function", () => {
      const args = [
        Type.atom("literal"),
        Type.atom("a b"),
        Type.keywordList([[Type.atom("escape"), Type.integer(1)]]),
      ];

      const reason = Type.tuple([Type.atom("badfun"), Type.integer(1)]);
      const {caught} = start({args: () => args, blockName: "inspectAtom"});

      assertRaisedReason(() => {
        throw caught;
      }, reason);

      // The plain call raises the same.
      assertRaisedReason(() => Elixir_Macro["inspect_atom/3"](...args), reason);
    });

    it("verifyModules gives the caller the error of an argument that isn't a function", () => {
      const args = [Type.integer(1)];
      const reason = Type.tuple([Type.atom("badfun"), Type.integer(1)]);
      const {caught} = start({args: () => args, blockName: "verifyModules"});

      assertRaisedReason(() => {
        throw caught;
      }, reason);

      // The plain call raises the same.
      assertRaisedReason(
        () => Elixir_Module_ParallelChecker["verify/1"](...args),
        reason,
      );
    });

    it("normalizeError leaves the details out for a formatter that isn't defined", () => {
      assert.deepStrictEqual(start(cases[1]), {
        returned: erlangError(Type.nil()),
      });
    });
  });

  describe("hibernate()", () => {
    const a = Type.atom("a");
    const b = Type.atom("b");
    const fun = Type.atom("woken");
    const module = Type.atom("hibernate_test");

    let depths;

    // Returns a block that hibernates with the given args, with a frame on the call stack and a
    // continuation that catches errors and returns [<the saved value>, <the error>].
    function buildHibernator(args) {
      const continuation = (stack, _label, thrown) => {
        x[0] = [stack.pop(), thrown];
        return stack.pop();
      };

      continuation.catches = true;

      const hibernator = () => {
        CallStack.push(buildFrame("caller"));
        args.forEach((arg, index) => (x[index] = arg));

        return Scheduler.hibernate;
      };

      return buildCaller(hibernator, continuation, ["saved"]);
    }

    beforeEach(() => {
      depths = [];

      // Notes how deep the stacks are and returns its args.
      Interpreter.definePausableFunction(
        "hibernate_test",
        "woken",
        2,
        (stack) => {
          depths.push([stack.length, CallStack.snapshot().length]);
          x[0] = [x[0], x[1]];
          return stack.pop();
        },
      );
    });

    afterEach(() => {
      delete globalThis[Interpreter.moduleJsName("hibernate_test")];
    });

    it("sleeps with empty stacks until a message arrives, then runs the function", () => {
      const process = Scheduler.spawn(
        buildHibernator([module, fun, Type.list([a, b])]),
        [],
      );

      const stack = process.stack;

      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(process.stack, stack);
      assert.strictEqual(stack.length, 1);
      assert.deepStrictEqual(process.frames, []);
      assert.deepStrictEqual(depths, []);

      Scheduler.send(process.pid, a);
      assert.deepStrictEqual(process.mailbox.toArray(), [a]);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, [a, b]);
      assert.deepStrictEqual(depths, [[1, 0]]);
    });

    it("is the call the process is at only while it sleeps", () => {
      const seen = [];

      Interpreter.definePausableFunction("hibernate_test", "woken", 0, () => {
        const {restingCall, hibernating} = Scheduler.current();
        seen.push(restingCall, hibernating);

        return state.stack.pop();
      });

      const process = Scheduler.spawn(
        buildHibernator([module, fun, Type.list()]),
        [],
      );

      assert.isFalse(process.hibernating);
      Scheduler.run();

      assert.isTrue(process.hibernating);

      assert.deepStrictEqual(
        process.restingCall,
        CallStack.newFrame("erlang", "hibernate", 3),
      );

      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.deepStrictEqual(seen, [null, false]);
    });

    it("runs the function at once when a message waits, and leaves the messages", () => {
      let messages;

      Interpreter.definePausableFunction("hibernate_test", "woken", 0, () => {
        messages = Scheduler.current().mailbox.toArray();
        return state.stack.pop();
      });

      const pauseSpy = sinon.spy(Scheduler, "pause");

      const process = Scheduler.spawn(
        buildHibernator([module, fun, Type.list()]),
        [],
      );

      Scheduler.send(process.pid, a);
      Scheduler.send(process.pid, b);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(messages, [a, b]);
      sinon.assert.notCalled(pauseSpy);
    });

    it("runs the function at once when the receive cursor is past all the messages", () => {
      const hibernator = buildHibernator([module, fun, Type.list([a, b])]);

      const process = Scheduler.spawn((stack) => {
        Scheduler.nextMessage();
        return hibernator(stack);
      }, []);

      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, [a, b]);
    });

    it("fails the process when the function raises", () => {
      const error = new HologramBoxedError(Type.atom("my_error"));

      Interpreter.definePausableFunction(
        "hibernate_test",
        "woken",
        0,
        buildThrower(error),
      );

      const process = Scheduler.spawn(
        buildHibernator([module, fun, Type.list()]),
        [],
      );

      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, error);
    });

    for (const [name, args] of [
      ["module", [Type.integer(1), fun, Type.list()]],
      ["function", [module, Type.bitstring("woken"), Type.list()]],
      ["args term that isn't a list", [module, fun, a]],
      ["improper args list", [module, fun, Type.improperList([a, b])]],
    ]) {
      it(`raises badarg in the caller for an invalid ${name}`, () => {
        const process = Scheduler.spawn(buildHibernator(args), []);

        // A waiting message makes no difference.
        Scheduler.send(process.pid, a);
        Scheduler.run();

        assert.strictEqual(process.status, "done");

        const [saved, error] = process.result;

        assert.strictEqual(saved, "saved");
        assert.instanceOf(error, HologramBoxedError);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(error.value, Type.atom("badarg"));
        assert.deepStrictEqual(depths, []);
      });
    }

    describe("in code that can't pause", () => {
      // Hibernates in a call from JS made by the running code. Returns the error, and the stacks
      // before the call and when it threw.
      function hibernateFromJs() {
        const {stack} = Scheduler.current();

        const readStacks = () => ({
          frames: CallStack.snapshot(),
          stack: [...stack],
        });

        let after;
        let error;

        CallStack.push(buildFrame("caller"));
        stack.push("unfinished");

        const before = readStacks();

        const port = sinon.stub(Erlang, "hibernate/3").callsFake((...args) => {
          // The call's own exit block is on top of what was there.
          after = readStacks();
          after.stack.pop();

          return port.wrappedMethod(...args);
        });

        try {
          Scheduler.callEntry(Scheduler.hibernate, [
            module,
            fun,
            Type.list([a, b]),
          ]);
        } catch (thrown) {
          error = thrown;
        } finally {
          port.restore();
        }

        const end = readStacks();

        stack.pop();
        CallStack.pop();

        return {after, before, end, error};
      }

      function assertRefused({after, before, end, error}) {
        assertCantWait(() => {
          throw error;
        }, "make the process sleep with :erlang.hibernate/3");

        assert.deepStrictEqual(after, before);
        assert.deepStrictEqual(end, before);
        assert.deepStrictEqual(depths, []);
      }

      for (const [description, messages] of [
        ["with a message waiting", [a]],
        ["with no message waiting", []],
      ]) {
        it(`throws like the port in the root process, ${description}`, () => {
          const root = Scheduler.current();

          messages.forEach((message) => Scheduler.send(root.pid, message));

          assertRefused(hibernateFromJs());
          assert.deepStrictEqual(root.mailbox.toArray(), messages);
        });

        it(`throws like the port in a function JS code calls from a spawned process, ${description}`, () => {
          let outcome;

          const process = Scheduler.spawn(() => {
            outcome = hibernateFromJs();
            x[0] = "finished";

            return state.stack.pop();
          }, []);

          messages.forEach((message) => Scheduler.send(process.pid, message));

          Scheduler.run();

          assertRefused(outcome);
          assert.strictEqual(process.status, "done");
          assert.strictEqual(process.result, "finished");
        });
      }
    });
  });

  describe("hibernateInPlace()", () => {
    const a = Type.atom("a");
    const ok = Type.atom("ok");

    // Returns a block that calls erlang:hibernate/0 with a frame on the call stack, and then returns the
    // result with the saved value and what the process looks like.
    function buildHibernator() {
      return buildCaller(
        () => {
          CallStack.push(buildFrame("caller"));
          return Scheduler.hibernateInPlace;
        },
        (stack) => {
          const {hibernating, mailbox} = Scheduler.current();
          x[0] = [x[0], stack.pop(), hibernating, mailbox.toArray()];

          return stack.pop();
        },
        ["saved"],
      );
    }

    it("sleeps with its stacks until a message arrives, which it leaves", () => {
      const process = Scheduler.spawn(buildHibernator(), []);
      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.isTrue(process.hibernating);
      assert.isNull(process.restingCall);
      assert.strictEqual(process.frames.length, 1);
      assert.include(process.stack, "saved");

      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, [ok, "saved", false, [a]]);
    });

    it("returns at once when a message waits", () => {
      const pauseSpy = sinon.spy(Scheduler, "pause");

      const process = Scheduler.spawn(buildHibernator(), []);
      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.deepStrictEqual(process.result, [ok, "saved", false, [a]]);
      sinon.assert.notCalled(pauseSpy);
    });

    it("stays asleep when it goes on without a message", () => {
      const process = Scheduler.spawn(buildHibernator(), []);
      Scheduler.run();

      Scheduler.resume(process);
      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.isTrue(process.hibernating);
    });
  });

  describe("spawn()", () => {
    it("keeps the parent, and the initial call of a process spawned with a fun", () => {
      const applyCall = CallStack.newFrame("erlang", "apply", 2);
      let child = null;

      const process = Scheduler.spawn((stack) => {
        child = Scheduler.spawn(() => null, []);
        return stack.pop();
      }, []);

      assert.strictEqual(process.parent, ERTS.INIT_PID);
      assert.deepStrictEqual(process.initialCall, applyCall);

      Scheduler.run();

      assert.strictEqual(child.parent, process.pid);
      assert.deepStrictEqual(child.initialCall, applyCall);
    });

    it("has the process at its initial call until it runs", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      assert.strictEqual(process.restingCall, process.initialCall);

      Scheduler.run();

      assert.isNull(process.restingCall);
      assert.isNotNull(process.initialCall);
    });
  });

  describe("stackFrames()", () => {
    const first = CallStack.newFrame("my_module", "first", 0);
    const second = CallStack.newFrame("my_module", "second", 1);

    function buildCode(frame) {
      const code = () => null;
      code.frame = frame;

      return code;
    }

    // The JS function of a group whose two members have the labels 5 to 7 and from 8 on.
    function buildGroup() {
      const group = () => null;

      group.members = [
        [5, {frame: first}],
        [8, {frame: second}],
      ];

      return group;
    }

    // Returns a waiting process with the entries on its stack, which goes on at the given block.
    function buildProcess(entries, next = () => null) {
      const process = Scheduler.spawn((stack) => {
        stack.push(...entries);
        return Scheduler.pause(next);
      }, []);

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      return process;
    }

    it("gives the functions on the stack, innermost first, and skips the other entries", () => {
      const process = buildProcess([
        Type.atom("a"),
        buildCode(first),
        3,
        () => null,
        buildCode(second),
      ]);

      assert.deepStrictEqual(Scheduler.stackFrames(process), [second, first]);
    });

    it("gives the member of a group that the label above it belongs to", () => {
      const group = buildGroup();

      for (const [label, frame] of [
        [5, first],
        [7, first],
        [8, second],
        [20, second],
      ]) {
        assert.deepStrictEqual(
          Scheduler.stackFrames(buildProcess([group, label])),
          [frame],
        );
      }
    });

    it("gives the member of a group that the process waits in", () => {
      const process = buildProcess([buildGroup()], 9);

      assert.deepStrictEqual(Scheduler.stackFrames(process), [second]);
    });

    it("gives the member of a group that waited for a promise that has settled", async () => {
      const process = Scheduler.spawn((stack) => {
        stack.push(buildGroup(), 9);

        return Scheduler.awaitPromise(Promise.resolve(1), stack.pop());
      }, []);

      Scheduler.run();
      assert.deepStrictEqual(Scheduler.stackFrames(process), [second]);

      // Suspended, so that it doesn't run when the promise settles.
      Scheduler.suspend(Scheduler.current(), process);
      await Promise.resolve();
      await Promise.resolve();

      assert.strictEqual(process.status, "runnable");
      assert.deepStrictEqual(Scheduler.stackFrames(process), [second]);
    });

    it("gives the member of a group that waits for a promise, in the promise's own then()", () => {
      globalThis.Hologram.config.stacktraces = false;
      const answers = [];

      // Asks directly, and in a function that JS calls in the process.
      const ask = (stack) => {
        answers.push(
          Scheduler.stackFrames(Scheduler.current()),
          Erlang["process_info/2"](
            Scheduler.current().pid,
            Type.atom("current_function"),
          ),
        );

        return stack.pop();
      };

      class MyPromise extends Promise {
        then() {
          ask([]);
          Scheduler.callEntry(ask, []);
        }
      }

      const process = Scheduler.spawn((stack) => {
        stack.push(buildGroup(), 9);

        return Scheduler.awaitPromise(new MyPromise(() => {}), stack.pop());
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "waiting");

      const info = Type.tuple([
        Type.atom("current_function"),
        Type.atom("undefined"),
      ]);

      assert.deepStrictEqual(answers, [
        [null, second],
        info,
        [null, second],
        info,
      ]);
    });

    it("starts with null for a running process, whose function isn't on the stack", () => {
      let frames = null;

      const process = Scheduler.spawn((stack) => {
        stack.push(buildCode(first), 2);
        frames = Scheduler.stackFrames(process);
        stack.length -= 2;

        return stack.pop();
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(frames, [null, first]);
    });

    it("is empty without compiled functions on the stack", () => {
      assert.deepStrictEqual(Scheduler.stackFrames(buildProcess([])), []);
      assert.deepStrictEqual(Scheduler.stackFrames(Scheduler.current()), []);
    });
  });

  describe("withOrigin()", () => {
    const origin1 = {epoch: 1, actorKeyChanges: 0};
    const origin2 = {epoch: 2, actorKeyChanges: 3};

    beforeEach(() => {
      ERTS.pageOrigin = () => origin2;
    });

    afterEach(() => {
      ERTS.pageOrigin = null;
    });

    it("returns the result", () => {
      assert.strictEqual(
        Scheduler.withOrigin(origin1, () => 123),
        123,
      );
    });

    for (const [title, origin] of [
      ["an origin", origin1],
      ["no origin", null],
    ]) {
      it(`gives ${title} to the root process and to what it spawns during the call`, () => {
        const spawned = Scheduler.withOrigin(origin, () => {
          assert.strictEqual(Scheduler.current().origin, origin);
          return Scheduler.spawn(identity, []);
        });

        assert.strictEqual(spawned.origin, origin);
        assert.isUndefined(Scheduler.current().origin);
        assert.strictEqual(Scheduler.originForSpawn(), origin2);
      });
    }

    it("gives the origin to the running process during the call", () => {
      const [spawned, after] = Scheduler.start(
        () => [
          Scheduler.withOrigin(origin1, () => Scheduler.spawn(identity, [])),
          Scheduler.current().origin,
        ],
        [],
      );

      assert.strictEqual(spawned.origin, origin1);
      assert.strictEqual(after, origin2);
    });

    it("leaves a process that runs during the call its own origin", () => {
      const process = Scheduler.spawn(() => {
        state.x[0] = Scheduler.current().origin;
        return state.stack.pop();
      }, []);

      Scheduler.withOrigin(origin1, () => Scheduler.run());

      assert.strictEqual(process.result, origin2);
    });

    it("puts the origin back when the call throws", () => {
      assert.throws(() =>
        Scheduler.withOrigin(origin1, buildThrower(new Error("my error"))),
      );

      assert.isUndefined(Scheduler.current().origin);
    });
  });

  describe("yield()", () => {
    it("returns true at once in the root process", () => {
      const log = [];

      Scheduler.spawn(() => {
        log.push("spawned");
        return state.stack.pop();
      }, []);

      const result = Scheduler.callEntry(Scheduler.yield, []);

      assert.deepStrictEqual(result, Type.boolean(true));
      assert.deepStrictEqual(log, []);
    });

    it("returns true at once in a function JS code calls from a spawned process", () => {
      let result;

      const process = Scheduler.spawn(() => {
        result = Scheduler.callEntry(Scheduler.yield, []);
        return state.stack.pop();
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(result, Type.boolean(true));
    });

    it("lets the processes that are ready run before it returns", () => {
      const log = [];

      // Logs its name, yields, and logs its name again.
      function logger() {
        const name = x[0];
        log.push(name);
        state.stack.push(name, loggerContinuation);
        return Scheduler.yield;
      }

      function loggerContinuation() {
        log.push(state.stack.pop());
        return state.stack.pop();
      }

      const processes = ["a", "b", "c"].map((name) =>
        Scheduler.spawn(logger, [name]),
      );

      Scheduler.run();

      assert.deepStrictEqual(log, ["a", "b", "c", "a", "b", "c"]);

      for (const process of processes) {
        assert.strictEqual(process.status, "done");
      }
    });

    it("returns true to a block", () => {
      const process = Scheduler.spawn((stack) => {
        stack.push("saved", (stack) => {
          x[0] = [stack.pop(), ...x];
          return stack.pop();
        });

        x[0] = "x0";
        x[1] = "x1";

        return Scheduler.yield;
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, ["saved", Type.boolean(true)]);
    });

    it("returns true to a label", () => {
      const process = Scheduler.spawn((stack) => {
        const continuation = (stack, label) => {
          x[0] = [stack.pop(), label, ...x];
          return stack.pop();
        };

        stack.push("saved", continuation, 4);

        return Scheduler.yield;
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, ["saved", 4, Type.boolean(true)]);
    });

    it("ends a process that only yields", () => {
      const process = Scheduler.spawn(Scheduler.yield, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, Type.boolean(true));
    });

    it("goes on each time in a process that is alone", () => {
      let count = 0;

      function loop(stack) {
        if (++count === 1_000) {
          x[0] = count;
          return stack.pop();
        }

        stack.push(loop);
        return Scheduler.yield;
      }

      const process = Scheduler.spawn(loop, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, 1_000);
    });
  });
  describe("yieldWithFrame()", () => {
    const frame = CallStack.newFrame("erlang", "yield", 0);

    // Spawns a process that yields and then returns what it got. Returns the process, and its frames on
    // the call stack and the scheduler's stackFrames() of it while it's out of its turn.
    function runYielding() {
      const process = Scheduler.spawn((stack) => {
        stack.push((stack) => {
          x[0] = {result: x[0], frames: CallStack.frames().length};
          return stack.pop();
        });

        return Scheduler.yieldWithFrame;
      }, []);

      let seen = null;

      Scheduler.spawn((stack) => {
        seen = {
          status: process.status,
          callStack: [...process.frames],
          stackFrames: Scheduler.stackFrames(process),
        };

        return stack.pop();
      }, []);

      Scheduler.run();

      return {process, seen};
    }

    it("has a frame on the call stack until it returns, with client stacktraces on", () => {
      globalThis.Hologram.config.stacktraces = true;
      const {process, seen} = runYielding();

      assert.strictEqual(seen.status, "runnable");
      assert.deepStrictEqual(seen.callStack, [frame]);

      assert.deepStrictEqual(process.result, {
        result: Type.boolean(true),
        frames: 0,
      });
    });

    it("is on the process's stack until it returns, with client stacktraces off", () => {
      globalThis.Hologram.config.stacktraces = false;
      const {process, seen} = runYielding();

      assert.strictEqual(seen.status, "runnable");
      assert.deepStrictEqual(seen.stackFrames, [frame]);

      assert.deepStrictEqual(process.result, {
        result: Type.boolean(true),
        frames: 0,
      });
    });

    it("calls the port in code that can't pause", () => {
      const result = Type.atom("my_result");
      const port = sinon.stub(Erlang, "yield/0").returns(result);

      try {
        assert.strictEqual(
          Scheduler.callEntry(Scheduler.yieldWithFrame, []),
          result,
        );

        sinon.assert.calledOnceWithExactly(port);
      } finally {
        port.restore();
      }
    });
  });

  describe("suspend() and unsuspend()", () => {
    const message = Type.atom("my_message");
    const reason = Type.atom("my_reason");

    let root;

    beforeEach(() => {
      root = Scheduler.current();
    });

    // Sends an exit signal from the root process, like exit/2 does.
    function exit(process, reason) {
      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");
    }

    // Starts a process that runs the block, and runs it until it waits.
    function spawnWaiting(entry) {
      const process = Scheduler.spawn(entry, []);
      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      return process;
    }

    // Starts a process that waits for a message and returns the first one.
    function spawnReceiver() {
      return spawnWaiting(receiver(() => true));
    }

    // Asserts that the process, which the root process suspends once, is ready to run but ends with
    // the result only once the suspend is gone.
    function assertRunsOnceUnsuspended(process, result) {
      Scheduler.run();
      assert.strictEqual(process.status, "runnable");

      assert.isTrue(Scheduler.unsuspend(root, process));
      Scheduler.run();
      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, result);
    }

    // Asserts that the process runs again, so nothing suspends it.
    function assertReceives(process) {
      assert.isNull(process.suspendedBy);

      Scheduler.send(process.pid, message);
      Scheduler.run();
      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, message);
    }

    describe("a suspended process", () => {
      it("gets a message sent to it only after the suspend", () => {
        const process = spawnReceiver();
        Scheduler.suspend(root, process);
        Scheduler.send(process.pid, message);

        assert.deepStrictEqual(process.mailbox.toArray(), [message]);
        assertRunsOnceUnsuspended(process, message);
      });

      it("keeps waiting after the suspend when nothing woke it", () => {
        const process = spawnReceiver();
        Scheduler.suspend(root, process);
        Scheduler.unsuspend(root, process);
        Scheduler.run();

        assert.strictEqual(process.status, "waiting");
        assertReceives(process);
      });

      it("doesn't run when it was queued already", () => {
        const process = spawnWaiting(pauser);
        Scheduler.resume(process, [123]);
        Scheduler.suspend(root, process);

        assertRunsOnceUnsuspended(process, 123);
      });

      it("doesn't start when it was just spawned", () => {
        const process = Scheduler.spawn(identity, [123]);
        Scheduler.suspend(root, process);

        assertRunsOnceUnsuspended(process, 123);
      });

      it("doesn't go on when its promise settles", async () => {
        const process = spawnWaiting((stack) =>
          Scheduler.awaitPromise(Promise.resolve("my value"), stack.pop()),
        );

        Scheduler.suspend(root, process);
        await nextMacrotask();

        assertRunsOnceUnsuspended(process, Type.bitstring("my value"));
      });

      it("doesn't go on after a yield", () => {
        const process = Scheduler.spawn(Scheduler.yield, []);

        // Runs while the process waits for its turn.
        Scheduler.spawn((stack) => {
          Scheduler.suspend(root, process);
          return stack.pop();
        }, []);

        assertRunsOnceUnsuspended(process, Type.boolean(true));
      });

      it("goes on in the same run when a running process takes the suspend away", () => {
        const process = spawnReceiver();
        Scheduler.suspend(root, process);
        Scheduler.send(process.pid, message);

        Scheduler.spawn((stack) => {
          Scheduler.unsuspend(root, process);
          return stack.pop();
        }, []);

        Scheduler.run();

        assert.strictEqual(process.result, message);
      });

      it("goes on in a microtask when the suspend is taken away outside the loop", async () => {
        const process = Scheduler.spawn(identity, [123]);
        Scheduler.suspend(root, process);
        await nextMacrotask();
        assert.strictEqual(process.status, "runnable");

        Scheduler.unsuspend(root, process);
        await nextMacrotask();
        assert.strictEqual(process.result, 123);
      });

      it("keeps its place and has one turn when the suspend ends while it's queued", () => {
        const log = [];

        // Logs its name three times, and yields after each.
        function logger(stack) {
          const [name, count] = x;

          if (count === 3) {
            return stack.pop();
          }

          log.push(name);
          stack.push(name, count + 1, (stack) => {
            x[1] = stack.pop();
            x[0] = stack.pop();
            return logger;
          });

          return Scheduler.yield;
        }

        const process = Scheduler.spawn(logger, ["a", 0]);
        Scheduler.spawn(logger, ["b", 0]);

        Scheduler.suspend(root, process);
        Scheduler.unsuspend(root, process);
        Scheduler.run();

        assert.deepStrictEqual(log, ["a", "b", "a", "b", "a", "b"]);
      });

      it("takes its place when the suspend ends, not when it was woken", () => {
        const log = [];

        const processes = ["a", "b"].map((name) =>
          spawnWaiting((stack) => {
            stack.push((stack) => {
              log.push(name);
              return stack.pop();
            });

            return receiver(() => true);
          }),
        );

        Scheduler.suspend(root, processes[0]);
        Scheduler.send(processes[0].pid, message);
        assert.isFalse(processes[0].isQueued);

        Scheduler.send(processes[1].pid, message);
        Scheduler.unsuspend(root, processes[0]);
        Scheduler.run();

        assert.deepStrictEqual(log, ["b", "a"]);
      });
    });

    describe("counts", () => {
      it("needs as many unsuspends as there were suspends", () => {
        const process = Scheduler.spawn(identity, [123]);
        Scheduler.suspend(root, process);
        Scheduler.suspend(root, process);

        assert.isTrue(Scheduler.unsuspend(root, process));
        assert.isTrue(Scheduler.isSuspending(root, process));
        assertRunsOnceUnsuspended(process, 123);
        assert.isFalse(Scheduler.isSuspending(root, process));
      });

      it("keeps the suspends of each process apart", () => {
        const suspender = spawnReceiver();
        const process = Scheduler.spawn(identity, [123]);
        Scheduler.suspend(root, process);
        Scheduler.suspend(suspender, process);

        assert.isTrue(Scheduler.unsuspend(suspender, process));
        assert.isFalse(Scheduler.unsuspend(suspender, process));
        assert.isTrue(Scheduler.isSuspending(root, process));
        assertRunsOnceUnsuspended(process, 123);
      });

      it("gives false for a process that doesn't suspend the target", () => {
        const process = spawnReceiver();
        const suspender = spawnReceiver();

        assert.isFalse(Scheduler.isSuspending(root, process));
        assert.isFalse(Scheduler.unsuspend(root, process));

        Scheduler.suspend(suspender, process);

        assert.isFalse(Scheduler.isSuspending(root, process));
        assert.isFalse(Scheduler.unsuspend(root, process));
        assert.isTrue(Scheduler.isSuspending(suspender, process));
      });

      it("raises when one of the processes has ended", () => {
        const ended = Scheduler.spawn(identity, []);
        Scheduler.run();

        for (const [process, target] of [
          [root, ended],
          [ended, root],
        ]) {
          assert.throws(
            () => Scheduler.suspend(process, target),
            HologramInterpreterError,
            "can't suspend from or on a process that has ended",
          );
        }
      });
    });

    describe("when a process ends", () => {
      it("ends the suspends of one that returns", () => {
        const process = spawnReceiver();
        const suspender = spawnReceiver();
        Scheduler.suspend(suspender, process);
        Scheduler.suspend(suspender, process);

        Scheduler.send(suspender.pid, message);
        Scheduler.run();

        assert.strictEqual(suspender.status, "done");
        assert.isNull(suspender.suspending);
        assertReceives(process);
      });

      it("ends the suspends of one that fails", () => {
        const process = spawnReceiver();

        const suspender = Scheduler.spawn(() => {
          Scheduler.suspend(state.process, process);
          throw new Error("my error");
        }, []);

        Scheduler.run();

        assert.strictEqual(suspender.status, "failed");
        assertReceives(process);
      });

      it("ends the suspends of one that an exit signal ends", () => {
        const process = spawnReceiver();
        const suspender = spawnReceiver();
        Scheduler.suspend(suspender, process);

        exit(suspender, reason);

        assert.strictEqual(suspender.status, "exited");
        assertReceives(process);
      });

      it("runs the ones that were woken while it suspended them, in the same run", () => {
        const processes = [spawnReceiver(), spawnReceiver()];

        Scheduler.spawn((stack) => {
          for (const process of processes) {
            Scheduler.suspend(state.process, process);
            Scheduler.send(process.pid, message);
          }

          return stack.pop();
        }, []);

        Scheduler.run();

        for (const process of processes) {
          assert.strictEqual(process.status, "done");
        }
      });

      it("leaves the suspends of the other processes", () => {
        const suspender = spawnReceiver();
        const process = Scheduler.spawn(identity, [123]);
        Scheduler.suspend(root, process);
        Scheduler.suspend(suspender, process);

        exit(suspender, reason);

        assertRunsOnceUnsuspended(process, 123);
      });

      it("takes a suspended one away from the processes that suspend it", () => {
        const process = spawnReceiver();
        const suspender = spawnReceiver();
        Scheduler.suspend(root, process);
        Scheduler.suspend(suspender, process);

        exit(process, reason);

        assert.isNull(process.suspendedBy);
        assert.isFalse(Scheduler.unsuspend(root, process));
        assert.strictEqual(root.suspending.size, 0);
        assert.strictEqual(suspender.suspending.size, 0);
      });

      it("ends both of two linked processes when one suspends the other", () => {
        const process = spawnReceiver();
        const suspender = spawnReceiver();
        Scheduler.link(suspender, process);
        Scheduler.suspend(suspender, process);
        Scheduler.send(process.pid, message);

        exit(suspender, reason);
        Scheduler.run();

        assert.strictEqual(suspender.status, "exited");
        assert.strictEqual(process.status, "exited");
      });
    });

    describe("exit signals to a suspended process", () => {
      it("end it at once", () => {
        const process = spawnReceiver();
        Scheduler.suspend(root, process);

        exit(process, reason);

        assert.strictEqual(process.status, "exited");
        assert.strictEqual(process.exitReason, reason);
      });

      it("end one that was ready to run, which then never runs", () => {
        const process = Scheduler.spawn(identity, [123]);
        Scheduler.suspend(root, process);

        exit(process, reason);
        Scheduler.run();

        assert.strictEqual(process.status, "exited");
        assert.isNull(process.result);
      });

      it("become messages when it traps exits", () => {
        const process = spawnReceiver();
        process.trapExit = true;
        Scheduler.suspend(root, process);

        exit(process, reason);

        const exitMessage = Type.tuple([
          Type.atom("EXIT"),
          ERTS.INIT_PID,
          reason,
        ]);

        assert.deepStrictEqual(process.mailbox.toArray(), [exitMessage]);
        assertRunsOnceUnsuspended(process, exitMessage);
      });
    });

    describe("the root process", () => {
      it("still runs code and gets messages", () => {
        const suspender = spawnReceiver();
        Scheduler.suspend(suspender, root);
        Scheduler.send(root.pid, message);

        const result = Scheduler.callEntry(
          receiver(() => true),
          [],
        );

        assert.strictEqual(result, message);
        assert.isTrue(Scheduler.isSuspending(suspender, root));
      });

      it("isn't queued when the suspend ends", () => {
        const suspender = spawnReceiver();
        Scheduler.suspend(suspender, root);

        assert.isTrue(Scheduler.unsuspend(suspender, root));
        assert.isNull(root.suspendedBy);
        assert.isFalse(root.isQueued);
        assert.strictEqual(root.status, "running");
      });
    });

    it("leaves a suspended output device answering at once", () => {
      const device = Scheduler.lookup(StandardDevices.userPid);
      const replyAs = Type.atom("my_ref");
      Scheduler.suspend(root, device);

      Scheduler.send(
        device.pid,
        Type.tuple([
          Type.atom("io_request"),
          root.pid,
          replyAs,
          Type.atom("my_request"),
        ]),
      );

      assert.deepStrictEqual(root.mailbox.toArray(), [
        Type.tuple([
          Type.atom("io_reply"),
          replyAs,
          Type.tuple([Type.atom("error"), Type.atom("request")]),
        ]),
      ]);

      assert.isTrue(Scheduler.unsuspend(root, device));
      assert.isFalse(device.isQueued);
      assert.strictEqual(device.status, "waiting");
    });
  });

  describe("mailboxes and receive", () => {
    const a = Type.atom("a");
    const b = Type.atom("b");
    const c = Type.atom("c");
    const d = Type.atom("d");

    it("keeps the messages sent to a process in send order", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.send(process.pid, a);
      Scheduler.send(process.pid, b);
      Scheduler.send(process.pid, c);

      assert.deepStrictEqual(process.mailbox.toArray(), [a, b, c]);
    });

    it("sends the message itself, not a copy", () => {
      const message = Type.list([Type.integer(1)]);

      Scheduler.send(ERTS.INIT_PID, message);

      assert.strictEqual(Scheduler.peekMessage(), message);
    });

    it("peekMessage() gives undefined for an empty mailbox", () => {
      assert.isUndefined(Scheduler.peekMessage());
    });

    it("peekMessage() gives undefined when the cursor is past the last message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.nextMessage();

      assert.isUndefined(Scheduler.peekMessage());
    });

    it("nextMessage() moves the cursor to the next message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);

      assert.strictEqual(Scheduler.peekMessage(), a);

      Scheduler.nextMessage();

      assert.strictEqual(Scheduler.peekMessage(), b);
    });

    it("resetReceive() moves the cursor back to the first message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);
      Scheduler.nextMessage();
      Scheduler.nextMessage();

      Scheduler.resetReceive();

      assert.strictEqual(Scheduler.peekMessage(), a);
    });

    it("removeMessage() at the first message removes it", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);

      Scheduler.removeMessage();

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [b]);
      assert.strictEqual(Scheduler.peekMessage(), b);
    });

    it("removeMessage() past the first message removes it and moves the cursor back to the first message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);
      Scheduler.send(ERTS.INIT_PID, c);
      Scheduler.nextMessage();

      Scheduler.removeMessage();

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a, c]);
      assert.strictEqual(Scheduler.peekMessage(), a);
    });

    it("takeMessage() takes out the first matching message and returns true", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);
      Scheduler.send(ERTS.INIT_PID, b);

      assert.isTrue(
        Scheduler.takeMessage(Scheduler.current(), (message) => message === b),
      );
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a, b]);
    });

    it("takeMessage() takes out the first message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);

      assert.isTrue(
        Scheduler.takeMessage(Scheduler.current(), (message) => message === a),
      );
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [b]);
      assert.strictEqual(Scheduler.peekMessage(), b);
    });

    it("takeMessage() returns false and takes nothing out when no message matches", () => {
      Scheduler.send(ERTS.INIT_PID, a);

      assert.isFalse(
        Scheduler.takeMessage(Scheduler.current(), (message) => message === b),
      );
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a]);
    });

    it("takeMessage() starts at the cursor without a marker, and moves it back to the first message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);
      Scheduler.send(ERTS.INIT_PID, c);

      for (const [message, isTaken, rest] of [
        [a, false, [a, b, c]],
        [c, true, [a, b]],
      ]) {
        Scheduler.nextMessage();

        const result = Scheduler.takeMessage(
          Scheduler.current(),
          (candidate) => candidate === message,
          ERTS.uniqueReference(),
        );

        assert.strictEqual(result, isTaken);
        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), rest);
        assert.strictEqual(Scheduler.peekMessage(), a);
      }
    });

    describe("markers", () => {
      it("useMarker() moves the cursor to the first message after the marker of the reference", () => {
        const ref = ERTS.uniqueReference();
        Scheduler.send(ERTS.INIT_PID, a);

        Scheduler.bindMarker(Scheduler.reserveMarker(), ref);
        Scheduler.send(ERTS.INIT_PID, b);
        Scheduler.useMarker(ref);

        assert.strictEqual(Scheduler.peekMessage(), b);
      });

      it("takeMessage() looks only at the messages after the marker of the reference", () => {
        const ref = ERTS.uniqueReference();
        const seen = [];
        Scheduler.send(ERTS.INIT_PID, a);
        Scheduler.bindMarker(Scheduler.reserveMarker(), ref);
        Scheduler.send(ERTS.INIT_PID, b);
        Scheduler.send(ERTS.INIT_PID, c);

        const matches = (message) => {
          seen.push(message);
          return message === c;
        };

        assert.isTrue(Scheduler.takeMessage(Scheduler.current(), matches, ref));
        assert.deepStrictEqual(seen, [b, c]);
        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a, b]);
        assert.strictEqual(Scheduler.peekMessage(), a);
      });

      it("reserveMarker() gives null for an empty mailbox, which bindMarker() takes", () => {
        const marker = Scheduler.reserveMarker();

        assert.isNull(marker);
        assert.doesNotThrow(() =>
          Scheduler.bindMarker(marker, ERTS.uniqueReference()),
        );
      });

      it("clearMarker() drops the marker of the reference", () => {
        const ref = ERTS.uniqueReference();
        Scheduler.send(ERTS.INIT_PID, a);
        Scheduler.bindMarker(Scheduler.reserveMarker(), ref);

        Scheduler.clearMarker(ref);
        Scheduler.useMarker(ref);

        assert.strictEqual(Scheduler.peekMessage(), a);
      });

      it("are the ones of the running process", () => {
        const ref = ERTS.uniqueReference();
        const seen = [];

        const process = Scheduler.spawn((stack) => {
          Scheduler.bindMarker(Scheduler.reserveMarker(), ref);
          Scheduler.useMarker(ref);
          seen.push(Scheduler.peekMessage());
          Scheduler.clearMarker(ref);
          Scheduler.resetReceive();
          Scheduler.useMarker(ref);
          seen.push(Scheduler.peekMessage());

          return stack.pop();
        }, []);

        Scheduler.send(ERTS.INIT_PID, a);
        Scheduler.bindMarker(Scheduler.reserveMarker(), ref);
        Scheduler.send(process.pid, b);
        Scheduler.run();

        assert.deepStrictEqual(seen, [undefined, b]);

        // The marker of the root process is still there.
        Scheduler.useMarker(ref);
        assert.isUndefined(Scheduler.peekMessage());
      });
    });

    it("receives a message sent after the mailbox was emptied", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.removeMessage();

      Scheduler.send(ERTS.INIT_PID, b);

      assert.strictEqual(Scheduler.peekMessage(), b);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [b]);
    });

    it("keeps the mailbox in order while messages are sent and removed", () => {
      const root = Scheduler.current();

      for (let i = 0; i < 10; ++i) {
        Scheduler.send(ERTS.INIT_PID, Type.integer(i));
      }

      for (let i = 0; i < 100; ++i) {
        Scheduler.send(ERTS.INIT_PID, Type.integer(i + 10));

        assert.deepStrictEqual(Scheduler.peekMessage(), Type.integer(i));

        Scheduler.removeMessage();
      }

      assert.deepStrictEqual(
        root.mailbox.toArray(),
        Array.from({length: 10}, (_, i) => Type.integer(i + 100)),
      );
    });

    it("receives selectively, leaving the other messages in order and the cursor at the first one", () => {
      let rest = null;
      let first = null;

      function inspector() {
        const process = Scheduler.current();
        rest = process.mailbox.toArray();
        first = Scheduler.peekMessage();
        return state.stack.pop();
      }

      function entry() {
        state.stack.push(inspector);
        return receiver((message) => message === c);
      }

      const process = Scheduler.spawn(entry, []);

      Scheduler.send(process.pid, a);
      Scheduler.send(process.pid, b);
      Scheduler.send(process.pid, c);
      Scheduler.send(process.pid, d);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, c);
      assert.deepStrictEqual(rest, [a, b, d]);
      assert.strictEqual(first, a);
    });

    it("waits for a matching message while other processes run, and looks only at the new message when woken", () => {
      const log = [];
      const seen = [];

      function sender() {
        log.push("sender");
        Scheduler.send(receiving.pid, b);
        return state.stack.pop();
      }

      const receiving = Scheduler.spawn(
        receiver((message) => message === b, seen),
        [],
      );

      Scheduler.send(receiving.pid, a);
      Scheduler.spawn(sender, []);

      Scheduler.run();

      assert.deepStrictEqual(log, ["sender"]);
      assert.deepStrictEqual(seen, [a, b]);
      assert.strictEqual(receiving.status, "done");
      assert.strictEqual(receiving.result, b);
    });

    it("waits in the waiting status until a message arrives", () => {
      const process = Scheduler.spawn(
        receiver(() => true),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.isTrue(process.waitingForMessage);

      Scheduler.send(process.pid, a);

      assert.strictEqual(process.status, "runnable");
      assert.isFalse(process.waitingForMessage);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, a);
    });

    it("ends the wait for a message when a waiting process is resumed directly", () => {
      const process = Scheduler.spawn(
        receiver(() => true),
        [],
      );

      Scheduler.run();
      Scheduler.resume(process);

      assert.isFalse(process.waitingForMessage);

      Scheduler.send(process.pid, a);

      assert.strictEqual(process.status, "runnable");
      assert.deepStrictEqual(process.mailbox.toArray(), [a]);
    });

    it("resumes a waiting process once for two messages sent before it runs", () => {
      const seen = [];

      const process = Scheduler.spawn(
        receiver((message) => message === c, seen),
        [],
      );

      Scheduler.run();

      const resumeSpy = sinon.spy(Scheduler, "resume");

      Scheduler.send(process.pid, b);
      Scheduler.send(process.pid, c);

      Scheduler.run();

      sinon.assert.calledOnce(resumeSpy);
      assert.deepStrictEqual(seen, [b, c]);
      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, c);
    });

    it("drops a message sent to a process that ended", () => {
      const process = Scheduler.spawn(identity, []);

      Scheduler.run();

      assert.doesNotThrow(() => Scheduler.send(process.pid, a));
      assert.isNull(process.mailbox);
    });

    it("drops a message sent to a PID no process has had", () => {
      assert.doesNotThrow(() => Scheduler.send(clientPid(5), a));
    });

    it("drops a message sent to a PID of another node", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.send(Type.pid("my_node@my_host", [3, 0, 0]), a);

      assert.deepStrictEqual(process.mailbox.toArray(), []);
    });

    it("collects the messages sent to the root process in its mailbox", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(clientPid(0), b);

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a, b]);
    });

    describe("priority messages", () => {
      const p1 = Type.atom("p1");
      const p2 = Type.atom("p2");
      const p3 = Type.atom("p3");

      function sendPriority(process, message) {
        const ref = ERTS.uniqueReference();
        Scheduler.alias(process, ref, "reply", true);
        Scheduler.sendToAlias(ref, message, true);
      }

      // The root process, with p1, p2 and p3 ahead of a and b.
      function filledRoot() {
        const process = Scheduler.current();

        Scheduler.send(process.pid, a);
        [p1, p2, p3].forEach((message) => sendPriority(process, message));
        Scheduler.send(process.pid, b);

        return process;
      }

      // Checks the messages in the mailbox, and that the first priorityCount of them are priority ones,
      // by where another priority message goes.
      function assertMailbox(process, messages, priorityCount) {
        assert.deepStrictEqual(process.mailbox.toArray(), messages);

        const probe = Type.atom("probe");
        sendPriority(process, probe);

        assert.strictEqual(
          process.mailbox.toArray().indexOf(probe),
          priorityCount,
        );

        Scheduler.takeMessage(process, (message) => message === probe);
      }

      it("go ahead of the ordinary ones, in send order", () => {
        assertMailbox(filledRoot(), [p1, p2, p3, a, b], 3);
      });

      it("go ahead only when both the alias and the send have the option", () => {
        const process = Scheduler.current();
        Scheduler.send(process.pid, a);

        for (const [aliasPriority, sendArgs] of [
          [true, []],
          [true, [false]],
          [false, [true]],
        ]) {
          const ref = ERTS.uniqueReference();
          Scheduler.alias(process, ref, "explicit_unalias", aliasPriority);
          Scheduler.sendToAlias(ref, b, ...sendArgs);
        }

        assertMailbox(process, [a, b, b, b], 0);
      });

      it("don't go ahead through the alias of a priority monitor", () => {
        const process = Scheduler.current();
        const ref = ERTS.uniqueReference();
        const type = Type.atom("process");
        const options = {alias: "explicit_unalias", priority: true};

        Scheduler.monitor(process, null, ref, type, a, options);
        Scheduler.send(process.pid, a);
        Scheduler.sendToAlias(ref, b, true);

        assertMailbox(process, [a, b], 0);
      });

      it("exitSignal() puts the EXIT message ahead with isPriority", () => {
        const process = Scheduler.current();
        const from = clientPid(5);
        process.trapExit = true;

        Scheduler.send(process.pid, a);
        Scheduler.exitSignal(from, process, b, "signal");
        Scheduler.exitSignal(from, process, c, "signal", true);

        const exitMessage = (reason) =>
          Type.tuple([Type.atom("EXIT"), from, reason]);

        assertMailbox(process, [exitMessage(c), a, exitMessage(b)], 1);
      });

      it("removeMessage() keeps the place of the next priority message", () => {
        for (const [index, rest, count] of [
          [0, [p2, p3, a, b], 2],
          [1, [p1, p3, a, b], 2],
          [2, [p1, p2, a, b], 2],
          [3, [p1, p2, p3, b], 3],
          [4, [p1, p2, p3, a], 3],
        ]) {
          Scheduler.reset();
          const process = filledRoot();

          for (let i = 0; i < index; ++i) {
            Scheduler.nextMessage();
          }

          Scheduler.removeMessage();

          assert.strictEqual(Scheduler.peekMessage(), rest[0]);
          assertMailbox(process, rest, count);
        }
      });

      it("takeMessage() keeps the place of the next priority message", () => {
        for (const [taken, rest, count] of [
          [p1, [p2, p3, a, b], 2],
          [p3, [p1, p2, a, b], 2],
          [a, [p1, p2, p3, b], 3],
        ]) {
          Scheduler.reset();
          const process = filledRoot();

          Scheduler.takeMessage(process, (message) => message === taken);

          assertMailbox(process, rest, count);
        }
      });

      it("takeMessage() moves the cursor back to the first priority message", () => {
        const process = filledRoot();

        for (let i = 0; i < 4; ++i) {
          Scheduler.nextMessage();
        }

        Scheduler.takeMessage(process, (message) => message === b);

        assert.strictEqual(Scheduler.peekMessage(), p1);
      });

      it("keep their place while messages are removed", () => {
        const process = filledRoot();

        Scheduler.removeMessage();
        Scheduler.removeMessage();

        sendPriority(process, p1);
        assertMailbox(process, [p3, p1, a, b], 2);

        Scheduler.removeMessage();
        Scheduler.removeMessage();

        assertMailbox(process, [a, b], 0);

        sendPriority(process, p2);
        assertMailbox(process, [p2, a, b], 1);

        Scheduler.removeMessage();
        Scheduler.removeMessage();
        Scheduler.removeMessage();
        assertMailbox(process, [], 0);

        Scheduler.send(process.pid, a);
        sendPriority(process, p3);
        assertMailbox(process, [p3, a], 1);
      });

      it("are what the receive sees next when it's past the other priority ones, and then it goes on where it was", () => {
        for (const [index, expected] of [
          [2, [p3, c, a, b, undefined]],
          [3, [c, a, b, undefined]],
          [4, [c, b, undefined]],
          [5, [c, undefined]],
        ]) {
          Scheduler.reset();
          const process = filledRoot();

          for (let i = 0; i < index; ++i) {
            Scheduler.nextMessage();
          }

          sendPriority(process, c);

          for (const message of expected) {
            assert.strictEqual(Scheduler.peekMessage(), message);
            Scheduler.nextMessage();
          }

          assertMailbox(process, [p1, p2, p3, c, a, b], 4);
        }
      });

      it("wake a process that waits past ordinary messages, which stay in order", () => {
        const seen = [];

        const process = Scheduler.spawn((stack) => {
          stack.push(pauser);
          return receiver((message) => message === p2, seen);
        }, []);

        Scheduler.send(process.pid, a);
        Scheduler.send(process.pid, b);
        Scheduler.run();
        assert.isUndefined(process.mailbox.peek());

        sendPriority(process, p1);
        Scheduler.run();

        assert.deepStrictEqual(seen, [a, b, p1]);
        assert.isTrue(process.waitingForMessage);

        sendPriority(process, p2);
        Scheduler.run();

        assert.deepStrictEqual(seen, [a, b, p1, p2]);
        assertMailbox(process, [p1, a, b], 1);
      });
    });

    it("waitForMessage() throws for the root process", () => {
      assertCantWait(
        () => Scheduler.waitForMessage(identity),
        "wait for a message",
      );

      assert.isFalse(Scheduler.current().waitingForMessage);
    });

    it("waitForMessage() moves the cursor back to the first message when it throws for the root process", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.nextMessage();

      assert.throws(() => Scheduler.waitForMessage(identity));

      assert.strictEqual(Scheduler.peekMessage(), a);
    });
  });

  describe("receive timeouts", () => {
    const a = Type.atom("a");
    const b = Type.atom("b");
    const timedOut = Type.atom("timed_out");

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });
    });

    afterEach(() => {
      Scheduler.reset();
      clock.restore();
    });

    // The block of a receive that timed out. Returns timedOut.
    function timeoutBlock() {
      Scheduler.resetReceive();
      x[0] = timedOut;
      return state.stack.pop();
    }

    // Returns a block that receives the first message equal to expected and returns it, or returns
    // timedOut when the timeout passes. Each message it looks at is pushed to seen.
    function timedReceiver(expected, timeout, seen = []) {
      function loop() {
        const message = Scheduler.peekMessage();

        if (message === undefined) {
          return Scheduler.waitForMessage(loop, timeout, timeoutBlock);
        }

        seen.push(message);

        if (message === expected) {
          Scheduler.removeMessage();
          x[0] = message;
          return state.stack.pop();
        }

        Scheduler.nextMessage();
        return loop;
      }

      return loop;
    }

    it("runs the timeout block when no message arrives in time", () => {
      const process = Scheduler.spawn(timedReceiver(a, 100), []);
      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(process.timeoutNext, timeoutBlock);

      clock.tick(99);
      assert.strictEqual(process.status, "waiting");

      clock.tick(2);
      assert.strictEqual(process.status, "runnable");
      assert.isFalse(process.waitingForMessage);
      assert.isNull(process.timeoutNext);

      Scheduler.run();
      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, timedOut);
      assert.isNull(process.receiveTimer);
    });

    describe("with labels", () => {
      // Waits with label 5 for a message and label 6 for the timeout, and ends with the label it goes
      // on at and the saved value.
      function spawnWaiting(timeout) {
        return Scheduler.spawn((stack) => {
          stack.push("saved", (stack, label) => {
            Scheduler.resetReceive();
            x[0] = [label, stack.pop()];
            return stack.pop();
          });

          return Scheduler.waitForMessage(5, timeout, 6);
        }, []);
      }

      it("goes on at the first one when a message arrives in time", () => {
        const process = spawnWaiting(100);
        Scheduler.run();
        Scheduler.send(process.pid, a);
        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, [5, "saved"]);
      });

      it("goes on at the second one when the timeout passes", () => {
        const process = spawnWaiting(100);
        Scheduler.run();
        assert.strictEqual(process.status, "waiting");

        clock.tick(101);
        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, [6, "saved"]);
      });

      it("goes on at the second one at once with timeout 0", () => {
        const process = spawnWaiting(0);
        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, [6, "saved"]);
      });
    });

    it("runs a process that timed out on a microtask", async () => {
      const process = Scheduler.spawn(timedReceiver(a, 100), []);
      Scheduler.run();

      clock.tick(101);
      await Promise.resolve();

      assert.strictEqual(process.result, timedOut);
    });

    it("takes a message that arrives in time and drops the timer", () => {
      let timerCount = null;
      let receiveTimer;

      function inspector() {
        timerCount = clock.countTimers();
        receiveTimer = Scheduler.current().receiveTimer;
        return state.stack.pop();
      }

      function entry() {
        state.stack.push(inspector);
        return timedReceiver(a, 100);
      }

      const process = Scheduler.spawn(entry, []);
      Scheduler.run();
      assert.strictEqual(clock.countTimers(), 1);

      clock.tick(50);
      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.strictEqual(process.result, a);
      assert.strictEqual(timerCount, 0);
      assert.isNull(receiveTimer);
    });

    it("keeps the first deadline when a message doesn't match", () => {
      const process = Scheduler.spawn(timedReceiver(a, 100), []);
      Scheduler.run();

      clock.tick(60);
      Scheduler.send(process.pid, b);
      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(clock.countTimers(), 1);

      clock.tick(39);
      assert.strictEqual(process.status, "waiting");

      clock.tick(2);
      Scheduler.run();
      assert.strictEqual(process.result, timedOut);
    });

    it("keeps the deadline when a waiting process is resumed directly", () => {
      const process = Scheduler.spawn(timedReceiver(a, 100), []);
      Scheduler.run();

      clock.tick(60);
      Scheduler.resume(process);
      assert.isNull(process.timeoutNext);

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      clock.tick(41);
      Scheduler.run();
      assert.strictEqual(process.result, timedOut);
    });

    it("takes a matching message when the deadline passes before the woken process runs", () => {
      const process = Scheduler.spawn(timedReceiver(a, 100), []);
      Scheduler.run();

      Scheduler.send(process.pid, b);
      Scheduler.send(process.pid, a);

      const resumeSpy = sinon.spy(Scheduler, "resume");
      clock.tick(200);
      sinon.assert.notCalled(resumeSpy);

      Scheduler.run();
      assert.strictEqual(process.result, a);
    });

    it("times out when the deadline passes before the woken process runs and no message matches", () => {
      const seen = [];
      const process = Scheduler.spawn(timedReceiver(a, 100, seen), []);
      Scheduler.run();

      Scheduler.send(process.pid, b);

      const resumeSpy = sinon.spy(Scheduler, "resume");
      clock.tick(200);
      sinon.assert.notCalled(resumeSpy);

      Scheduler.run();
      assert.deepStrictEqual(seen, [b]);
      assert.strictEqual(process.result, timedOut);
    });

    it("keeps a message that arrives after the timeout in the mailbox", () => {
      let messages = null;

      function inspector() {
        messages = Scheduler.current().mailbox.toArray();
        return state.stack.pop();
      }

      function entry() {
        state.stack.push(inspector);
        return timedReceiver(a, 100);
      }

      const process = Scheduler.spawn(entry, []);
      Scheduler.run();

      clock.tick(101);
      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.strictEqual(process.result, timedOut);
      assert.deepStrictEqual(messages, [a]);
    });

    it("gives a receive after one that timed out its own deadline", () => {
      function entry() {
        state.stack.push(timedReceiver(a, 50));
        return timedReceiver(a, 100);
      }

      const process = Scheduler.spawn(entry, []);
      Scheduler.run();

      clock.tick(101);
      Scheduler.run();
      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(clock.countTimers(), 1);

      clock.tick(49);
      assert.strictEqual(process.status, "waiting");

      clock.tick(2);
      Scheduler.run();
      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, timedOut);
    });

    it("doesn't wait with timeout 0", () => {
      const seen = [];
      const process = Scheduler.spawn(timedReceiver(a, 0, seen), []);
      Scheduler.send(process.pid, b);

      Scheduler.run();

      assert.deepStrictEqual(seen, [b]);
      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, timedOut);
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("gives the timeout block for timeout 0 in the root process", () => {
      assert.strictEqual(
        Scheduler.waitForMessage(identity, 0, timeoutBlock),
        timeoutBlock,
      );
    });

    it("throws for a timeout above 0 in the root process", () => {
      assertCantWait(
        () => Scheduler.waitForMessage(identity, 1, timeoutBlock),
        "wait for a message",
      );

      assert.strictEqual(clock.countTimers(), 0);
    });

    it("sets no timer for an infinite timeout", () => {
      const process = Scheduler.spawn(timedReceiver(a, Infinity), []);
      Scheduler.run();

      assert.strictEqual(process.status, "waiting");
      assert.isNull(process.receiveTimer);
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("takeMessage() in the middle of a receive drops its timer only when it takes a message", () => {
      for (const taken of [a, b]) {
        // Takes the message after the first wait, then waits again.
        const process = Scheduler.spawn(() => {
          const loop = () => Scheduler.waitForMessage(loop, 100, timeoutBlock);

          return Scheduler.waitForMessage(
            () => {
              Scheduler.takeMessage(process, (message) => message === taken);
              return loop;
            },
            100,
            timeoutBlock,
          );
        }, []);

        Scheduler.run();
        clock.tick(60);
        Scheduler.send(process.pid, a);
        Scheduler.run();
        clock.tick(60);
        Scheduler.run();

        assert.strictEqual(process.status, taken === a ? "waiting" : "done");

        clock.tick(41);
        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.strictEqual(process.result, timedOut);
      }
    });

    it("drops the timer of a process that ends in the middle of a receive", () => {
      function waiter() {
        return Scheduler.waitForMessage(identity, 100, timeoutBlock);
      }

      const process = Scheduler.spawn(waiter, []);
      Scheduler.run();
      assert.strictEqual(clock.countTimers(), 1);

      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.isNull(process.receiveTimer);
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("drops the timer of a process that throws in the middle of a receive", () => {
      function thrower() {
        Scheduler.waitForMessage(identity, 100, timeoutBlock);
        throw new Error("my_error");
      }

      const process = Scheduler.spawn(thrower, []);
      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.isNull(process.receiveTimer);
      assert.isNull(process.timeoutNext);
      assert.strictEqual(clock.countTimers(), 0);
    });

    describe("of a suspended process", () => {
      let root;

      beforeEach(() => {
        root = Scheduler.current();
      });

      // Starts a process that receives a with timeout 100, and suspends it after 60 ms.
      function spawnSuspended() {
        const process = Scheduler.spawn(timedReceiver(a, 100), []);
        Scheduler.run();
        clock.tick(60);
        Scheduler.suspend(root, process);

        return process;
      }

      // Asserts that the waiting process times out after 40 ms, not before.
      function assertTimesOutAfterRest(process) {
        clock.tick(39);
        Scheduler.run();
        assert.strictEqual(process.status, "waiting");

        clock.tick(2);
        Scheduler.run();
        assert.strictEqual(process.status, "done");
        assert.strictEqual(process.result, timedOut);
      }

      it("stop, and go on with the time left after the suspend", () => {
        const process = spawnSuspended();
        assert.strictEqual(clock.countTimers(), 0);

        clock.tick(1_000);
        assert.strictEqual(process.status, "waiting");

        Scheduler.unsuspend(root, process);
        assertTimesOutAfterRest(process);
      });

      it("go on only after the last of several suspends", () => {
        const process = spawnSuspended();
        const other = Scheduler.spawn(pauser, []);
        Scheduler.run();

        clock.tick(20);
        Scheduler.suspend(root, process);
        Scheduler.suspend(other, process);

        Scheduler.unsuspend(root, process);
        Scheduler.unsuspend(root, process);
        clock.tick(1_000);
        assert.strictEqual(process.status, "waiting");

        Scheduler.unsuspend(other, process);
        assertTimesOutAfterRest(process);
      });

      it("go on when the process that suspends it ends", () => {
        const process = Scheduler.spawn(timedReceiver(a, 100), []);
        const suspender = Scheduler.spawn(pauser, []);
        Scheduler.run();
        clock.tick(60);
        Scheduler.suspend(suspender, process);
        clock.tick(1_000);

        Scheduler.resume(suspender);
        Scheduler.run();
        assert.strictEqual(suspender.status, "done");

        assertTimesOutAfterRest(process);
      });

      it("keep the time left when a message that doesn't match arrives", () => {
        const process = spawnSuspended();

        clock.tick(1_000);
        Scheduler.send(process.pid, b);
        clock.tick(1_000);

        Scheduler.unsuspend(root, process);
        Scheduler.run();
        assertTimesOutAfterRest(process);
      });

      it("give way to a matching message that arrived meanwhile", () => {
        const process = spawnSuspended();

        clock.tick(1_000);
        Scheduler.send(process.pid, a);

        Scheduler.unsuspend(root, process);
        Scheduler.run();
        assert.strictEqual(process.result, a);
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("pass soon after the suspend when the deadline had passed before it", () => {
        const process = Scheduler.spawn(timedReceiver(a, 100), []);
        Scheduler.run();

        // Moves the clock past the deadline without running the JS timeout, as on a busy main thread.
        const fakeNow = performance.now;
        performance.now = () => 200;
        Scheduler.suspend(root, process);
        performance.now = fakeNow;

        clock.tick(1_000);
        assert.strictEqual(process.status, "waiting");

        Scheduler.unsuspend(root, process);
        assert.strictEqual(process.status, "waiting");

        clock.tick(1);
        Scheduler.run();
        assert.strictEqual(process.result, timedOut);
      });

      it("run the timeout block after the suspend when the timeout passed before it", () => {
        const process = Scheduler.spawn(timedReceiver(a, 100), []);
        Scheduler.run();
        clock.tick(101);
        assert.strictEqual(process.status, "runnable");

        Scheduler.suspend(root, process);
        Scheduler.run();
        assert.strictEqual(process.status, "runnable");

        Scheduler.unsuspend(root, process);
        Scheduler.run();
        assert.strictEqual(process.result, timedOut);
      });

      it("are dropped when it ends", () => {
        const process = spawnSuspended();

        Scheduler.exitSignal(
          ERTS.INIT_PID,
          process,
          Type.atom("my_reason"),
          "exit",
        );

        assert.strictEqual(process.status, "exited");
        assert.isNull(process.receiveTimer);
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("are dropped by reset()", () => {
        const process = spawnSuspended();
        const receiveTimer = process.receiveTimer;

        Scheduler.reset();

        assert.isNull(process.receiveTimer);
        assert.isNull(receiveTimer.onExpire);
        assert.strictEqual(clock.countTimers(), 0);
      });
    });

    it("reset() drops the timers of all processes", () => {
      Scheduler.spawn(timedReceiver(a, 100), []);
      Scheduler.spawn(timedReceiver(a, 200), []);
      Scheduler.run();
      assert.strictEqual(clock.countTimers(), 2);

      Scheduler.reset();

      assert.strictEqual(clock.countTimers(), 0);
    });
  });

  describe("message timers", () => {
    const a = Type.atom("a");
    const b = Type.atom("b");
    const name = Type.atom("my_name");

    let clock, ref;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      ref = ERTS.uniqueReference();
    });

    afterEach(() => {
      Scheduler.reset();
      clock.restore();
    });

    // A reference equal to the given one, but another object.
    function copyRef(ref) {
      return Type.reference(ref.node, ref.creation, ref.idWords.slice());
    }

    // Starts a process that waits for a message and returns the first one.
    function spawnReceiver() {
      const process = Scheduler.spawn(
        receiver(() => true),
        [],
      );

      Scheduler.run();

      return process;
    }

    it("sends the message at the deadline, not before", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();
      clock.tick(50);

      Scheduler.startTimer(ref, process.pid, a, 150);

      clock.tick(99);
      assert.deepStrictEqual(process.mailbox.toArray(), []);

      clock.tick(2);
      assert.deepStrictEqual(process.mailbox.toArray(), [a]);

      clock.tick(1_000);
      assert.deepStrictEqual(process.mailbox.toArray(), [a]);
    });

    it("sends the message for a deadline in the past, but not before startTimer() returns", () => {
      clock.tick(100);
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 50);

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
      assert.strictEqual(Scheduler.readTimer(ref), 0);

      clock.tick(1);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a]);
    });

    it("wakes a process that waits for a message", async () => {
      const process = spawnReceiver();
      Scheduler.startTimer(ref, process.pid, a, 100);

      clock.tick(101);
      assert.strictEqual(process.status, "runnable");

      await Promise.resolve();
      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, a);
    });

    it("sends the message to the root process", () => {
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);
      clock.tick(101);

      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a]);
    });

    it("sets no timer for a process that ended", () => {
      const process = Scheduler.spawn(identity, [1]);
      Scheduler.run();

      Scheduler.startTimer(ref, process.pid, a, 100);

      assert.strictEqual(clock.countTimers(), 0);
      assert.isNull(Scheduler.readTimer(ref));
      assert.isNull(Scheduler.cancelTimer(ref));
    });

    it("sets a timer for a name", () => {
      Scheduler.startTimer(ref, name, a, 100);
      assert.strictEqual(Scheduler.readTimer(ref), 100);

      clock.tick(40);
      assert.strictEqual(Scheduler.cancelTimer(ref), 60);
      assert.isNull(Scheduler.readTimer(ref));
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("sends nothing when a timer for a name nobody has expires", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();
      Scheduler.register(Type.atom("other_name"), process);

      Scheduler.startTimer(ref, name, a, 100);
      clock.tick(101);

      assert.deepStrictEqual(process.mailbox.toArray(), []);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
      assert.isNull(Scheduler.readTimer(ref));
    });

    it("sends the message to a name registered before the timer is set", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();
      Scheduler.register(name, process);

      Scheduler.startTimer(ref, name, a, 100);

      clock.tick(99);
      assert.deepStrictEqual(process.mailbox.toArray(), []);

      clock.tick(2);
      assert.deepStrictEqual(process.mailbox.toArray(), [a]);
      assert.isNull(Scheduler.readTimer(ref));
    });

    it("sends the message to a name registered after the timer is set", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();

      Scheduler.startTimer(ref, name, a, 100);
      clock.tick(50);
      Scheduler.register(name, process);

      clock.tick(51);
      assert.deepStrictEqual(process.mailbox.toArray(), [a]);
    });

    it("sends nothing to a name unregistered before the timer expires", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();
      Scheduler.register(name, process);

      Scheduler.startTimer(ref, name, a, 100);
      Scheduler.unregister(name);

      clock.tick(101);
      assert.deepStrictEqual(process.mailbox.toArray(), []);
      assert.isNull(Scheduler.readTimer(ref));
    });

    it("sends the message to the process that took over the name of one that ended", () => {
      const process = spawnReceiver();
      Scheduler.register(name, process);
      Scheduler.startTimer(ref, name, a, 100);

      Scheduler.send(process.pid, b);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      const nextProcess = Scheduler.spawn(pauser, []);
      Scheduler.run();
      Scheduler.register(name, nextProcess);

      clock.tick(101);
      assert.deepStrictEqual(nextProcess.mailbox.toArray(), [a]);
    });

    it("readTimer() gives the milliseconds left and keeps the timer running", () => {
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);
      assert.strictEqual(Scheduler.readTimer(ref), 100);

      clock.tick(30);
      assert.strictEqual(Scheduler.readTimer(copyRef(ref)), 70);

      clock.tick(71);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a]);
    });

    it("cancelTimer() gives the milliseconds left and stops the timer", () => {
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);

      clock.tick(30);
      assert.strictEqual(Scheduler.cancelTimer(copyRef(ref)), 70);
      assert.strictEqual(clock.countTimers(), 0);

      assert.isNull(Scheduler.cancelTimer(ref));
      assert.isNull(Scheduler.readTimer(ref));

      clock.tick(1_000);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("cancelTimer() gives 0 and stops the timer when its deadline has passed but it hasn't expired yet", () => {
      clock.tick(100);
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 50);

      assert.strictEqual(Scheduler.cancelTimer(ref), 0);

      clock.tick(1_000);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
    });

    it("gives null for a reference that has never had a timer", () => {
      assert.isNull(Scheduler.readTimer(ref));
      assert.isNull(Scheduler.cancelTimer(ref));
    });

    it("gives null for the reference of a timer that expired", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();

      Scheduler.startTimer(ref, process.pid, a, 100);
      clock.tick(101);

      assert.isNull(Scheduler.readTimer(ref));
      assert.isNull(Scheduler.cancelTimer(ref));
      assert.strictEqual(process.timers.size, 0);
    });

    it("cancels one of the timers of a process and keeps the others", () => {
      const otherRef = ERTS.uniqueReference();
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);
      Scheduler.startTimer(otherRef, ERTS.INIT_PID, b, 100);

      Scheduler.cancelTimer(ref);
      assert.strictEqual(Scheduler.readTimer(otherRef), 100);

      clock.tick(101);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [b]);
    });

    it("drops the timers to a process that ends, and keeps the ones to other processes", () => {
      const process = spawnReceiver();
      const secondRef = ERTS.uniqueReference();
      const rootRef = ERTS.uniqueReference();

      Scheduler.startTimer(ref, process.pid, a, 100);
      Scheduler.startTimer(secondRef, process.pid, a, 200);
      Scheduler.startTimer(rootRef, ERTS.INIT_PID, b, 100);

      Scheduler.send(process.pid, a);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.isNull(process.timers);
      assert.isNull(Scheduler.readTimer(ref));
      assert.isNull(Scheduler.cancelTimer(secondRef));
      assert.strictEqual(Scheduler.readTimer(rootRef), 100);
      assert.strictEqual(clock.countTimers(), 1);
    });

    it("drops the timers to a process that fails", () => {
      function thrower() {
        Scheduler.startTimer(ref, Scheduler.current().pid, a, 100);
        throw new Error("my_error");
      }

      const process = Scheduler.spawn(thrower, []);
      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.isNull(process.timers);
      assert.isNull(Scheduler.readTimer(ref));
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("drops both the receive timer and the message timers of a process that ends", () => {
      function waiter() {
        return Scheduler.waitForMessage(identity, 100, identity);
      }

      const process = Scheduler.spawn(waiter, []);
      Scheduler.run();
      Scheduler.startTimer(ref, process.pid, a, 200);
      assert.strictEqual(clock.countTimers(), 2);

      Scheduler.send(process.pid, b);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("keeps a timer set by a process that ended", () => {
      function starter() {
        Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);
        return state.stack.pop();
      }

      Scheduler.spawn(starter, []);
      Scheduler.run();

      clock.tick(101);
      assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a]);
    });

    describe("to a suspended process", () => {
      let process, root;

      beforeEach(() => {
        root = Scheduler.current();
        process = Scheduler.spawn(pauser, []);
        Scheduler.run();
      });

      function assertMessages(expected) {
        assert.deepStrictEqual(process.mailbox.toArray(), expected);
      }

      it("stop, and go on with the time left after the suspend", () => {
        Scheduler.startTimer(ref, process.pid, a, 100);
        clock.tick(60);
        Scheduler.suspend(root, process);
        assert.strictEqual(clock.countTimers(), 0);

        clock.tick(1_000);
        assertMessages([]);

        Scheduler.unsuspend(root, process);
        clock.tick(39);
        assertMessages([]);

        clock.tick(2);
        assertMessages([a]);
        assert.isNull(Scheduler.readTimer(ref));
      });

      it("go on only after the last of several suspends", () => {
        const other = Scheduler.spawn(pauser, []);
        Scheduler.run();

        Scheduler.startTimer(ref, process.pid, a, 100);
        Scheduler.suspend(root, process);
        Scheduler.suspend(root, process);
        Scheduler.suspend(other, process);

        Scheduler.unsuspend(other, process);
        Scheduler.unsuspend(root, process);
        clock.tick(1_000);
        assertMessages([]);

        Scheduler.unsuspend(root, process);
        clock.tick(101);
        assertMessages([a]);
      });

      it("keep the time left over several suspends in a row", () => {
        Scheduler.startTimer(ref, process.pid, a, 100);

        for (let i = 0; i < 3; ++i) {
          clock.tick(30);
          Scheduler.suspend(root, process);
          clock.tick(1_000);
          Scheduler.unsuspend(root, process);
        }

        assert.strictEqual(Scheduler.readTimer(ref), 10);

        clock.tick(11);
        assertMessages([a]);
      });

      it("start with the full time after the suspend when set meanwhile", () => {
        Scheduler.suspend(root, process);
        Scheduler.startTimer(ref, process.pid, a, 100);
        assert.strictEqual(clock.countTimers(), 0);

        clock.tick(1_000);
        assertMessages([]);

        Scheduler.unsuspend(root, process);
        clock.tick(99);
        assertMessages([]);

        clock.tick(2);
        assertMessages([a]);
      });

      it("wait for the end of the suspend also with time 0", () => {
        Scheduler.suspend(root, process);
        Scheduler.startTimer(ref, process.pid, a, 0);

        clock.tick(1_000);
        assertMessages([]);

        Scheduler.unsuspend(root, process);
        assertMessages([]);

        clock.tick(1);
        assertMessages([a]);
      });

      it("send their messages in the order they were set when they have the same time left", () => {
        // Each reading of the clock takes a while, so the timers would cross a whole millisecond.
        const fakeNow = performance.now;
        let elapsed = 0;
        performance.now = () => (elapsed += 0.4);

        const messages = [];

        for (let i = 0; i < 10; ++i) {
          const message = Type.integer(i);
          messages.push(message);

          Scheduler.startTimer(
            ERTS.uniqueReference(),
            process.pid,
            message,
            100,
          );
        }

        Scheduler.suspend(root, process);
        Scheduler.unsuspend(root, process);
        performance.now = () => fakeNow.call(performance) + elapsed;

        clock.tick(200);
        performance.now = fakeNow;
        assertMessages(messages);
      });

      it("send a message before the receive times out when both have the same time left", () => {
        const receiving = Scheduler.spawn(() => {
          const loop = () => {
            const message = Scheduler.peekMessage();

            if (message === undefined) {
              return Scheduler.waitForMessage(loop, 100, () =>
                assert.fail("timed out"),
              );
            }

            Scheduler.removeMessage();
            x[0] = message;
            return state.stack.pop();
          };

          return loop;
        }, []);

        Scheduler.run();
        Scheduler.startTimer(ref, receiving.pid, a, 100);

        // Each reading of the clock takes a while, so with one reading per timer the receive would
        // have less time left than the message, also once rounded up to whole milliseconds.
        const fakeNow = performance.now;
        let elapsed = 0;
        performance.now = () => fakeNow.call(performance) + (elapsed += 0.7);

        Scheduler.suspend(root, receiving);
        Scheduler.unsuspend(root, receiving);
        performance.now = () => fakeNow.call(performance) + elapsed;

        clock.tick(101);
        performance.now = fakeNow;
        Scheduler.run();
        assert.strictEqual(receiving.result, a);
      });

      it("go on when they are to its name", () => {
        const otherRef = ERTS.uniqueReference();
        Scheduler.register(name, process);

        Scheduler.startTimer(ref, name, a, 100);
        Scheduler.suspend(root, process);
        Scheduler.startTimer(otherRef, name, b, 200);

        clock.tick(101);
        assertMessages([a]);

        clock.tick(100);
        assertMessages([a, b]);
      });

      it("leave the ones to other processes running", () => {
        Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);
        Scheduler.suspend(root, process);

        clock.tick(101);
        assert.deepStrictEqual(root.mailbox.toArray(), [a]);
      });

      it("readTimer() gives the time left at the suspend, standing still", () => {
        const otherRef = ERTS.uniqueReference();
        Scheduler.startTimer(ref, process.pid, a, 100);
        clock.tick(60);
        Scheduler.suspend(root, process);
        Scheduler.startTimer(otherRef, process.pid, b, 160);

        clock.tick(1_000);
        assert.strictEqual(Scheduler.readTimer(ref), 40);
        assert.strictEqual(Scheduler.readTimer(otherRef), 100);

        Scheduler.unsuspend(root, process);
        clock.tick(10);
        assert.strictEqual(Scheduler.readTimer(ref), 30);
        assert.strictEqual(Scheduler.readTimer(otherRef), 90);
      });

      it("cancelTimer() gives the time left at the suspend and stops the timer", () => {
        Scheduler.startTimer(ref, process.pid, a, 100);
        clock.tick(60);
        Scheduler.suspend(root, process);
        clock.tick(1_000);

        assert.strictEqual(Scheduler.cancelTimer(ref), 40);
        assert.isNull(Scheduler.readTimer(ref));
        assert.isNull(Scheduler.cancelTimer(ref));

        Scheduler.unsuspend(root, process);
        clock.tick(1_000);
        assertMessages([]);
      });

      it("are dropped when it ends", () => {
        const otherRef = ERTS.uniqueReference();
        Scheduler.startTimer(ref, process.pid, a, 100);
        Scheduler.suspend(root, process);
        Scheduler.startTimer(otherRef, process.pid, b, 100);

        Scheduler.exitSignal(
          ERTS.INIT_PID,
          process,
          Type.atom("my_reason"),
          "exit",
        );

        assert.strictEqual(process.status, "exited");
        assert.isNull(process.timers);
        assert.isNull(Scheduler.readTimer(ref));
        assert.isNull(Scheduler.readTimer(otherRef));
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("stop and go on for the root process and the output devices", () => {
        const device = Scheduler.lookup(StandardDevices.userPid);

        for (const target of [root, device]) {
          const targetRef = ERTS.uniqueReference();

          Scheduler.startTimer(
            targetRef,
            target.pid,
            a,
            performance.now() + 100,
          );

          Scheduler.suspend(process, target);
          clock.tick(1_000);
          assert.strictEqual(Scheduler.readTimer(targetRef), 100);

          Scheduler.unsuspend(process, target);
          clock.tick(101);
          assert.isNull(Scheduler.readTimer(targetRef));
        }

        assert.deepStrictEqual(root.mailbox.toArray(), [a]);
      });

      it("are dropped by reset(), paused or resumed, also the ones to the root process", () => {
        const resumed = Scheduler.spawn(pauser, []);
        Scheduler.run();
        const targets = [process, root, resumed];

        const refs = targets.map((target) => {
          const targetRef = ERTS.uniqueReference();
          Scheduler.startTimer(targetRef, target.pid, a, 100);

          return targetRef;
        });

        Scheduler.suspend(resumed, process);
        Scheduler.suspend(resumed, root);
        Scheduler.suspend(process, resumed);
        Scheduler.unsuspend(process, resumed);
        assert.strictEqual(clock.countTimers(), 1);

        Scheduler.reset();

        assert.strictEqual(clock.countTimers(), 0);

        for (const targetRef of refs) {
          assert.isNull(Scheduler.readTimer(targetRef));
        }

        clock.tick(1_000);
        assert.deepStrictEqual(root.mailbox.toArray(), []);
        assertMessages([]);
      });

      it("run again for the new root process after reset()", () => {
        Scheduler.suspend(process, root);
        Scheduler.reset();

        Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);
        clock.tick(101);

        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), [a]);
      });
    });

    it("reset() drops all timers", () => {
      const process = spawnReceiver();
      const rootRef = ERTS.uniqueReference();
      const nameRef = ERTS.uniqueReference();

      Scheduler.startTimer(ref, process.pid, a, 100);
      Scheduler.startTimer(rootRef, ERTS.INIT_PID, a, 100);
      Scheduler.startTimer(nameRef, name, a, 100);
      assert.strictEqual(clock.countTimers(), 3);

      Scheduler.reset();

      assert.strictEqual(clock.countTimers(), 0);
      assert.isNull(Scheduler.readTimer(ref));
      assert.isNull(Scheduler.readTimer(rootRef));
      assert.isNull(Scheduler.readTimer(nameRef));
    });
  });

  describe("thrown errors", () => {
    let error;

    beforeEach(() => {
      error = new HologramBoxedError(
        Type.atom("my_reason"),
        Type.atom("throw"),
      );
    });

    it("runs the nearest continuation that catches errors with its label and the error", () => {
      const innerCatcher = sinon.spy(buildCatcher());
      innerCatcher.catches = true;

      const outerCatcher = sinon.spy(buildCatcher());
      outerCatcher.catches = true;

      const inner = buildCaller(buildThrower(error), innerCatcher);
      const process = Scheduler.spawn(buildCaller(inner, outerCatcher), []);
      const stack = process.stack;

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.returned.caught, error);
      assert.isNull(process.error);
      assert.isFalse(consoleErrorStub.called);

      sinon.assert.calledOnceWithExactly(
        innerCatcher,
        stack,
        CATCHER_LABEL,
        error,
      );

      // Run as a plain continuation, once the inner one has handled the error.
      sinon.assert.calledOnceWithExactly(outerCatcher, stack, CATCHER_LABEL);
    });

    it("drops the continuations that don't catch errors and the saved values above the one that does", () => {
      const skipped = sinon.spy();

      const savedValues = [
        1,
        null,
        undefined,
        Type.atom("a"),
        Type.list([Type.integer(1)]),
        {catches: true},
      ];

      const inner = buildCaller(buildThrower(error), skipped, savedValues);
      const middle = buildCaller(inner, skipped, savedValues);

      const process = Scheduler.spawn(buildCaller(middle, buildCatcher()), []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);
      assert.isFalse(skipped.called);
    });

    it("leaves the frame of the continuation that catches the error on the stack", () => {
      function catcher(stack, _label, thrown) {
        const saved2 = stack.pop();
        const saved1 = stack.pop();
        x[0] = [saved1, saved2, thrown];
        return stack.pop();
      }

      catcher.catches = true;

      const process = Scheduler.spawn(
        buildCaller(buildThrower(error), catcher, ["a", "b"]),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, ["a", "b", error]);
    });

    it("runs the next continuation that catches errors when one throws the error again", () => {
      const rethrower = sinon.spy((_stack, _label, thrown) => {
        throw thrown;
      });

      rethrower.catches = true;

      const inner = buildCaller(buildThrower(error), rethrower);
      const process = Scheduler.spawn(buildCaller(inner, buildCatcher()), []);
      const stack = process.stack;

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);

      sinon.assert.calledOnceWithExactly(
        rethrower,
        stack,
        CATCHER_LABEL,
        error,
      );
    });

    it("goes on with the blocks the continuation that catches the error returns", () => {
      const error2 = new HologramBoxedError(
        Type.atom("my_reason_2"),
        Type.atom("throw"),
      );

      // Calls another function that throws, with a continuation that catches its error.
      const recaller = buildCaller(buildThrower(error2), buildCatcher());
      recaller.catches = true;

      const process = Scheduler.spawn(
        buildCaller(buildThrower(error), recaller),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error2);
    });

    it("fails the process with a proxy around a boxed error, past the continuations that catch errors", () => {
      const proxy = new Proxy(error, {});
      const catcher = sinon.spy();
      catcher.catches = true;

      const process = Scheduler.spawn(
        buildCaller(buildThrower(proxy), catcher),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, proxy);
      assert.isFalse(catcher.called);
    });

    it("fails the process when no continuation catches the error", () => {
      const skipped = sinon.spy();

      const process = Scheduler.spawn(
        buildCaller(buildThrower(error), skipped),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, error);
      assert.isNull(process.stack);
      assert.isFalse(skipped.called);
      sinon.assert.calledOnce(consoleErrorStub);
    });

    it("fails the process at once for a JS error", () => {
      const jsError = new Error("my error");
      const catcher = sinon.spy();
      catcher.catches = true;

      const process = Scheduler.spawn(
        buildCaller(buildThrower(jsError), catcher),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, jsError);
      assert.isFalse(catcher.called);
    });

    it("fails the process at once for an error thrown after the block paused", () => {
      const catcher = sinon.spy();
      catcher.catches = true;

      function pausingThrower() {
        Scheduler.pause(identity);
        throw error;
      }

      const process = Scheduler.spawn(buildCaller(pausingThrower, catcher), []);

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, error);
      assert.isFalse(catcher.called);
    });

    it("catches an error thrown after the process is resumed", () => {
      function pausingThrower() {
        return Scheduler.pause(buildThrower(error));
      }

      const process = Scheduler.spawn(
        buildCaller(pausingThrower, buildCatcher()),
        [],
      );

      Scheduler.run();
      Scheduler.resume(process);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);
    });

    it("catches an error thrown under 100,000 nested calls", () => {
      const skipped = sinon.spy();

      function nest() {
        const n = x[0];

        if (n === 0) {
          throw error;
        }

        state.stack.push(n, skipped);
        x[0] = n - 1;
        return nest;
      }

      const process = Scheduler.spawn(
        buildCaller(nest, buildCatcher()),
        [100_000],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result.caught, error);
      assert.isFalse(skipped.called);
    });
  });

  describe("catchLevel()", () => {
    it("is 0 for the root process", () => {
      assert.strictEqual(Scheduler.catchLevel(Scheduler.current()), 0);
    });

    it("is the number of functions on the process's stack that catch errors", () => {
      const process = Scheduler.spawn((stack) => {
        stack.push(buildCatcher(), identity, buildCatcher());
        return Scheduler.pause(() => stack.pop());
      }, []);

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(Scheduler.catchLevel(process), 2);
    });
  });

  describe("error reports", () => {
    const frame = {...buildFrame("my_fun"), file: "lib/my_module.ex", line: 11};
    const struct = Type.errorStruct("MyError", "my message");

    const report =
      "** (MyError) my message\n    lib/my_module.ex:11: MyModule.my_fun/0\n";

    const message = `\n\n${report}\nJavaScript stacktrace:`;

    // Raises the way compiled code does, in a function with a frame of its own.
    const raiser = Scheduler.tracedEntry(frame, () => {
      throw new HologramBoxedError(struct);
    });

    const hasMessage = (error) => Object.hasOwn(error, "message");

    // Returns a continuation that throws the error it catches again.
    function buildRethrower() {
      const rethrower = (_stack, _label, thrown) => {
        throw thrown;
      };

      rethrower.catches = true;

      return rethrower;
    }

    beforeEach(() => {
      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;

      const {deferring} = HologramBoxedError;
      HologramBoxedError.deferring = false;
      assert.isFalse(deferring);
    });

    for (const kind of ["error", "throw", "exit"]) {
      it(`aren't built for an error a continuation catches, ${kind} kind`, () => {
        const blameError = sinon.spy(Interpreter, "blameError");
        const formatBoxedError = sinon.spy(Interpreter, "formatBoxedError");

        const thrower = () => {
          throw new HologramBoxedError(struct, Type.atom(kind));
        };

        const inner = buildCaller(thrower, buildRethrower());
        const process = Scheduler.spawn(buildCaller(inner, buildCatcher()), []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(process.result.caught.value, struct);
        assert.isFalse(hasMessage(process.result.caught));
        sinon.assert.notCalled(blameError);
        sinon.assert.notCalled(formatBoxedError);
      });
    }

    it("are built for an error that leaves a call from JS", () => {
      const error = thrownBy(() => Scheduler.callEntry(raiser, []));

      assert.isTrue(hasMessage(error));
      assert.strictEqual(error.message, message);
    });

    it("are built for an error a continuation throws again out of a call from JS", () => {
      const caller = buildCaller(raiser, buildRethrower());
      const error = thrownBy(() => Scheduler.callEntry(caller, []));

      assert.isTrue(hasMessage(error));
      assert.strictEqual(error.message, message);
    });

    it("aren't built for an error that leaves a call from JS made in a block", () => {
      let error;

      const process = Scheduler.spawn((stack) => {
        error = thrownBy(() => Scheduler.callEntry(raiser, []));
        x[0] = HologramBoxedError.deferring;

        return stack.pop();
      }, []);

      Scheduler.run();

      assert.isFalse(hasMessage(error));

      // The flag of the outer blocks is still on after the call.
      assert.isTrue(process.result);
    });

    it("aren't built for an error that fails a spawned process, which has its exit reason and crash report", () => {
      const process = Scheduler.spawn(
        buildCaller(raiser, buildRethrower()),
        [],
      );

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.isFalse(hasMessage(process.error));

      assert.deepStrictEqual(
        process.exitReason,
        Type.tuple([struct, Type.list([CallStack.boxFrame(frame)])]),
      );

      sinon.assert.calledOnceWithExactly(
        consoleErrorStub,
        `Process #PID<0.3.0> raised an exception\n${report}`,
      );
    });

    it("aren't built for the exit of a spawned process, whose reason isn't inspected", () => {
      const formatBoxedError = sinon.spy(Interpreter, "formatBoxedError");
      const inspect = sinon.spy(Interpreter, "inspect");

      const process = Scheduler.spawn(() => {
        throw new HologramBoxedError(struct, Type.atom("exit"));
      }, []);

      Scheduler.run();

      assert.strictEqual(process.exitReason, struct);
      assert.isFalse(hasMessage(process.error));
      sinon.assert.notCalled(formatBoxedError);
      sinon.assert.notCalled(inspect);
      sinon.assert.notCalled(consoleErrorStub);
    });

    describe("for the caller of start()", () => {
      const derivedStruct = Type.struct("MyDerivedError", [
        [Type.atom("__exception__"), Type.boolean(true)],
      ]);

      const derivedReason = Type.tuple([derivedStruct, Type.list()]);

      const derivedRaiser = () => {
        throw new HologramBoxedError(derivedStruct);
      };

      afterEach(() => {
        delete globalThis.Elixir_MyDerivedError;
      });

      it("are built when the process fails at once", () => {
        const error = thrownBy(() => Scheduler.start(pausable(raiser), []));

        assert.isTrue(hasMessage(error));
        assert.strictEqual(error.message, message);
      });

      it("are built when the process fails after a pause", async () => {
        let process;

        const promise = Scheduler.start(
          pausable(() => {
            process = Scheduler.current();
            return Scheduler.pause(raiser);
          }),
          [],
        );

        Scheduler.resume(process);

        const error = await promise.then(
          () => assert.fail("the promise wasn't rejected"),
          (reason) => reason,
        );

        assert.isTrue(hasMessage(error));
        assert.strictEqual(error.message, message);
      });

      it("are built in the process, where message/1 can catch errors", () => {
        let messageProcess;
        let process;

        globalThis.Elixir_MyDerivedError = {
          "message/1": () => {
            messageProcess = Scheduler.current();

            const {caught} = Scheduler.callEntry(
              buildCaller(raiser, buildCatcher()),
              [],
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            return Type.mapGet(caught.value, Type.atom("message"));
          },
        };

        const error = thrownBy(() =>
          Scheduler.start(() => {
            process = Scheduler.current();
            derivedRaiser();
          }, []),
        );

        assert.strictEqual(messageProcess, process);

        assert.strictEqual(
          error.message,
          "\n\n** (MyDerivedError) my message\nJavaScript stacktrace:",
        );
      });

      it("are built for an error of switchIn, where message/1 can catch errors", () => {
        globalThis.Elixir_MyDerivedError = {
          "message/1": () => {
            const {caught} = Scheduler.callEntry(
              buildCaller(raiser, buildCatcher()),
              [],
            );

            // eslint-disable-next-line hologram/no-term-field-access -- not a term
            return Type.mapGet(caught.value, Type.atom("message"));
          },
        };

        const error = thrownBy(() =>
          Scheduler.start(() => null, [], {switchIn: derivedRaiser}),
        );

        assert.strictEqual(
          error.message,
          "\n\n** (MyDerivedError) my message\nJavaScript stacktrace:",
        );
      });

      it("don't replace the exit when message/1 of an error of switchOut ends the process", () => {
        const other = Type.atom("other");
        let process;

        globalThis.Elixir_MyDerivedError = {
          "message/1": () => {
            Scheduler.exitSignal(ERTS.INIT_PID, process, other, "exit");
            return Type.bitstring("my message");
          },
        };

        const error = thrownBy(() =>
          Scheduler.start(
            () => {
              process = Scheduler.current();
            },
            [],
            {
              // Its report is built only once switchOut has thrown it.
              switchOut: buildThrower(
                HologramBoxedError.underived(derivedStruct),
              ),
            },
          ),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(error.value, other);
        assert.strictEqual(process.status, "exited");
        assert.strictEqual(process.exitReason, other);
        sinon.assert.calledOnce(consoleErrorStub);
      });

      it("don't replace the error when message/1 ends the process with an exit signal", () => {
        let process;

        globalThis.Elixir_MyDerivedError = {
          "message/1": () => {
            const self = Scheduler.current();
            Scheduler.exitSignal(self.pid, self, Type.atom("other"), "exit");
          },
        };

        const error = thrownBy(() =>
          Scheduler.start(() => {
            process = Scheduler.current();
            derivedRaiser();
          }, []),
        );

        assert.isTrue(HologramBoxedError.is(error));
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(error.value, derivedStruct);
        assert.isTrue(hasMessage(error));
        assert.include(error.message, "** (exit) :other");
        assert.strictEqual(process.status, "failed");
        assert.deepStrictEqual(process.exitReason, derivedReason);
      });

      it("don't keep the process from ending when the error can't be read", () => {
        let process;

        const thrown = thrownBy(() =>
          Scheduler.start(() => {
            process = Scheduler.current();

            const error = new HologramBoxedError(struct);

            Object.defineProperty(error, "kind", {
              get() {
                throw new Error("boom");
              },
            });

            throw error;
          }, []),
        );

        assert.strictEqual(thrown, process.error);
        assert.strictEqual(process.status, "failed");
        assert.isNull(Scheduler.lookup(process.pid));
      });
    });

    for (const [kind, reason, banner] of [
      ["error", struct, "** (MyError) my message"],
      [
        "throw",
        Type.tuple([Type.atom("nocatch"), struct]),
        "** (ErlangError) Erlang error: {:nocatch, ",
      ],
    ]) {
      it(`list all the frames in the crash report, but not in the exit reason, ${kind} kind`, () => {
        const frames = [1, 1, 2, 3, 4, 5, 6, 7, 8, 9].map((line) => ({
          ...frame,
          line,
        }));

        const process = Scheduler.spawn(() => {
          const error = new HologramBoxedError(struct, Type.atom(kind));
          error.stacktrace = frames;

          throw error;
        }, []);

        Scheduler.run();

        assert.deepStrictEqual(
          process.exitReason,
          Type.tuple([
            reason,
            Type.list(
              [1, 2, 3, 4, 5, 6, 7, 8].map((line) =>
                CallStack.boxFrame({...frame, line}),
              ),
            ),
          ]),
        );

        sinon.assert.calledOnce(consoleErrorStub);
        const crashReport = consoleErrorStub.firstCall.args[0];

        assert.include(crashReport, banner);

        assert.deepStrictEqual(
          crashReport.match(/(?<=lib\/my_module\.ex:)\d+/g).map(Number),
          [1, 1, 2, 3, 4, 5, 6, 7, 8, 9],
        );
      });
    }

    describe("an error whose value can't be inspected", () => {
      const value = Type.struct("MyApp.Faulty", [
        [Type.atom("a"), Type.integer(1)],
      ]);

      const valueText = "%{__struct__: MyApp.Faulty, a: 1}";

      const faultText =
        "(message derivation failed: ** (throw) :inspect_failed)";

      const nocatch = Type.tuple([Type.atom("nocatch"), value]);
      const withStacktrace = (reason) => Type.tuple([reason, Type.list()]);

      let undefineInspectFixture;

      const kinds = [
        ["error", withStacktrace(value)],
        ["throw", withStacktrace(nocatch)],
        ["exit", value],
      ];

      const buildError = (kind) =>
        new HologramBoxedError(value, Type.atom(kind));

      const spawnThrower = (kind) =>
        Scheduler.spawn(() => {
          throw buildError(kind);
        }, []);

      beforeEach(() => {
        undefineInspectFixture = defineInspectFixture({
          implementations: {
            "MyApp.Faulty": () => {
              throw new HologramBoxedError(
                Type.atom("inspect_failed"),
                Type.atom("throw"),
              );
            },
          },
          structFields: {"MyApp.Faulty": ["a"]},
        });
      });

      afterEach(() => undefineInspectFixture());

      for (const [kind, exitReason] of kinds) {
        it(`ends a process with its own reason, ${kind} kind`, () => {
          const process = spawnThrower(kind);
          Scheduler.run();

          assert.deepStrictEqual(process.exitReason, exitReason);
        });

        it(`gives a monitor its own reason, ${kind} kind`, () => {
          const process = spawnThrower(kind);
          const root = Scheduler.current();
          const ref = ERTS.uniqueReference();

          Scheduler.monitor(
            root,
            process,
            ref,
            Type.atom("process"),
            process.pid,
          );

          Scheduler.run();

          assert.deepStrictEqual(
            Scheduler.peekMessage(),
            Type.tuple([
              Type.atom("DOWN"),
              ref,
              Type.atom("process"),
              process.pid,
              exitReason,
            ]),
          );
        });

        it(`keeps its reason after it passed through a JS callback, ${kind} kind`, () => {
          const process = Scheduler.spawn(() => {
            const callback = unbox(
              syncFunFixture([], () => {
                throw buildError(kind);
              }),
              Type.atom("nil"),
            );

            callback();
          }, []);

          Scheduler.run();

          assert.deepStrictEqual(process.exitReason, exitReason);
        });

        it(`is what start() throws, ${kind} kind`, () => {
          const error = buildError(kind);
          let process;

          const thrown = thrownBy(() =>
            Scheduler.start(() => {
              process = Scheduler.current();
              throw error;
            }, []),
          );

          assert.strictEqual(thrown, error);
          assert.isTrue(Object.hasOwn(thrown, "message"));
          assert.include(thrown.message, faultText);
          assert.deepStrictEqual(process.exitReason, exitReason);
          sinon.assert.notCalled(consoleErrorStub);
        });
      }

      it("isn't logged for an exit", () => {
        spawnThrower("exit");
        Scheduler.run();

        sinon.assert.notCalled(consoleErrorStub);
      });

      for (const [kind, originalText] of [
        ["error", valueText],
        ["throw", `{:nocatch, ${valueText}}`],
      ]) {
        const banner = `** (ErlangError) %{__struct__: ErlangError, __exception__: true, original: ${originalText}, reason: nil} ${faultText}`;

        for (const [name, frames, stacktraceText] of [
          ["with", [frame], "\n    lib/my_module.ex:11: MyModule.my_fun/0\n"],
          ["without", [], ""],
        ]) {
          it(`is logged as a map with the failure, ${kind} kind, ${name} a stacktrace`, () => {
            Scheduler.spawn(() => {
              const error = buildError(kind);
              error.stacktrace = frames;

              throw error;
            }, []);

            const next = Scheduler.spawn(identity, []);
            Scheduler.run();

            sinon.assert.calledOnceWithExactly(
              consoleErrorStub,
              `Process #PID<0.3.0> raised an exception\n${banner}${stacktraceText}`,
            );

            assert.strictEqual(next.status, "done");
          });
        }
      }

      it("is what start() throws for an exit signal with that reason", () => {
        const linked = Scheduler.spawn(pauser, []);
        Scheduler.run();

        const thrown = thrownBy(() =>
          Scheduler.start(() => {
            const self = Scheduler.current();
            Scheduler.link(self, linked);
            Scheduler.exitSignal(self.pid, linked, value, "exit");
          }, []),
        );

        assert.isTrue(HologramBoxedError.is(thrown));
        assert.strictEqual(thrown.kind, Type.atom("exit"));
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(thrown.value, value);

        assert.strictEqual(
          thrown.message,
          `\n\n** (exit) ${valueText} ${faultText}\nJavaScript stacktrace:`,
        );
      });
    });

    describe("the text of an error that has the PID of the running process", () => {
      const rootText = Interpreter.inspect(ERTS.INIT_PID);

      const exception = Type.struct("MyApp.SelfError", [
        [Type.atom("__exception__"), Type.boolean(true)],
      ]);

      const value = Type.struct("MyApp.Self", [
        [Type.atom("a"), Type.integer(1)],
      ]);

      // Its struct has the text of the inspected value.
      const badarg = Type.tuple([Type.atom("badarg"), value]);

      const badargBanner = `** (ArgumentError) argument error: ${rootText}`;

      const blamedException = Type.errorStruct(
        "MyApp.BlamedSelfError",
        "my message",
      );

      // The frame names the module whose format_error/2 tells what's wrong with the first arg.
      const formattedFrame = {
        ...buildFrame("my_fun"),
        arityOrArgs: Type.list([Type.integer(1)]),
        errorInfo: Type.map([
          [Type.atom("module"), Type.alias("MyApp.SelfFormatter")],
        ]),
      };

      const cases = [
        ["message/1", exception, "error", `** (MyApp.SelfError) ${rootText}`],
        [
          "blame/2",
          blamedException,
          "error",
          `** (MyApp.BlamedSelfError) ${rootText}`,
        ],
        [
          "format_error/2",
          Type.atom("badarg"),
          "error",
          `** (ArgumentError) ${buildMultiArgumentErrorMsg([[1, rootText]])}\n    MyModule.my_fun(1)\n`,
          [formattedFrame],
        ],
        ["Inspect", badarg, "error", badargBanner],
        [
          "Inspect",
          value,
          "throw",
          `** (ErlangError) Erlang error: {:nocatch, ${rootText}}`,
        ],
      ];

      let undefineInspectFixture;

      function assertCrashReport(banner) {
        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          `Process #PID<0.3.0> raised an exception\n${banner}`,
        );
      }

      beforeEach(() => {
        const readSelf = () =>
          Type.bitstring(Interpreter.inspect(Scheduler.current().pid));

        globalThis.Elixir_MyApp_SelfError = {"message/1": readSelf};

        globalThis.Elixir_MyApp_BlamedSelfError = {
          "blame/2": (struct, stacktrace) =>
            Type.tuple([
              Type.mapPut(struct, Type.atom("message"), readSelf()),
              stacktrace,
            ]),
        };

        globalThis.Elixir_MyApp_SelfFormatter = {
          "format_error/2": () => Type.map([[Type.integer(1), readSelf()]]),
        };

        undefineInspectFixture = defineInspectFixture({
          implementations: {"MyApp.Self": readSelf},
          structFields: {"MyApp.Self": ["a"]},
        });
      });

      afterEach(() => {
        undefineInspectFixture();
        delete globalThis.Elixir_MyApp_BlamedSelfError;
        delete globalThis.Elixir_MyApp_SelfError;
        delete globalThis.Elixir_MyApp_SelfFormatter;
      });

      for (const [name, reason, kind, banner, frames = []] of cases) {
        const thrower = () => {
          const error = HologramBoxedError.underived(reason, Type.atom(kind));
          error.stacktrace = frames;
          error.rederive();

          throw error;
        };

        it(`is worked out outside the crashed process, with one report, ${name}, ${kind} kind`, () => {
          const formatBoxedError = sinon.spy(Interpreter, "formatBoxedError");

          Scheduler.spawn(thrower, []);
          Scheduler.run();

          assertCrashReport(banner);
          sinon.assert.calledOnce(formatBoxedError);
        });

        it(`is worked out again after the error passed through a JS callback, ${name}, ${kind} kind`, () => {
          const process = Scheduler.spawn(() => {
            unbox(syncFunFixture([], thrower), Type.atom("nil"))();
          }, []);

          Scheduler.run();

          assert.include(process.error.message, "#PID<0.3.0>");
          assertCrashReport(banner);
        });
      }

      it("is worked out again after a rescue that didn't match read the struct", () => {
        // The text is read from the struct then.
        sinon.stub(Interpreter, "blameError").throws(new Error("my fault"));

        const rescuer = (_stack, _label, thrown) => {
          assert.deepStrictEqual(
            thrown.struct,
            Type.errorStruct("ArgumentError", "argument error: #PID<0.3.0>"),
          );

          throw thrown;
        };

        rescuer.catches = true;

        Scheduler.spawn(
          buildCaller(() => {
            throw new HologramBoxedError(badarg);
          }, rescuer),
          [],
        );

        Scheduler.run();

        assertCrashReport(
          `${badargBanner} (message derivation failed: my fault)`,
        );
      });

      it("has the PID of the process when the process rescues the error", () => {
        const process = Scheduler.spawn(
          buildCaller(
            buildCaller(() => {
              throw new HologramBoxedError(badarg);
            }, buildCatcher()),
            () => {
              x[0] = x[0].caught.struct;
              return state.stack.pop();
            },
          ),
          [],
        );

        Scheduler.run();

        assert.deepStrictEqual(
          process.result,
          Type.errorStruct("ArgumentError", "argument error: #PID<0.3.0>"),
        );

        sinon.assert.notCalled(consoleErrorStub);
      });
    });

    describe("the deferring flag", () => {
      const endings = [
        ["a return", identity],
        ["a boxed error", raiser],
        ["a JS error", buildThrower(new TypeError("my fault"))],
        [
          "a ProcessExit",
          buildThrower(new ProcessExit(Type.atom("my_reason"))),
        ],
      ];

      for (const [name, block] of endings) {
        it(`is on while blocks run, and off after ${name}`, () => {
          const flags = [];

          const entry = () => {
            flags.push(HologramBoxedError.deferring);
            return block;
          };

          try {
            Scheduler.callEntry(entry, []);
          } catch {
            // Only the flag matters here.
          }

          flags.push(HologramBoxedError.deferring);

          Scheduler.spawn(entry, []);
          Scheduler.run();
          flags.push(HologramBoxedError.deferring);

          assert.deepStrictEqual(flags, [true, false, true, false]);
        });
      }

      it("is off after a process pauses", () => {
        const process = Scheduler.spawn(pauser, []);

        Scheduler.run();

        assert.strictEqual(process.status, "waiting");
        assert.isFalse(HologramBoxedError.deferring);
      });

      it("is off after the unwinding throws", () => {
        const overflow = new RangeError("Maximum call stack size exceeded");
        const popStub = sinon.stub(CallStack, "pop").throws(overflow);
        const error = thrownBy(() => Scheduler.callEntry(raiser, []));
        popStub.restore();

        assert.strictEqual(error, overflow);
        assert.isFalse(HologramBoxedError.deferring);
      });
    });
  });

  describe("tracedEntry() and dropFrame()", () => {
    // Returns a function as the interpreter defines it with client stacktraces on.
    function buildFunction(functionName, body) {
      const frame = buildFrame(functionName);

      return {frame, entry: Scheduler.tracedEntry(frame, body)};
    }

    function frameNames() {
      return CallStack.snapshot().map((frame) => frame.function);
    }

    function returnFrameNames() {
      x[0] = frameNames();
      return state.stack.pop();
    }

    describe("with traced entries", () => {
      beforeEach(() => {
        globalThis.Hologram.config.stacktraces = true;
      });

      afterEach(() => {
        globalThis.Hologram.config.stacktraces = false;
      });

      it("runs the function's block with the stack", () => {
        const body = sinon.spy(identity);
        const fun = buildFunction("my_fun", body);
        const process = Scheduler.spawn(fun.entry, []);
        const stack = process.stack;

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        sinon.assert.calledOnceWithExactly(body, stack);
      });

      it("keeps the frame of a function until it returns", () => {
        const callee = buildFunction("callee", returnFrameNames);

        function callerContinuation() {
          x[0] = [x[0], frameNames()];
          return state.stack.pop();
        }

        const caller = buildFunction(
          "caller",
          buildCaller(callee.entry, callerContinuation),
        );

        function outerContinuation() {
          x[0] = [...x[0], frameNames()];
          return state.stack.pop();
        }

        const process = Scheduler.spawn(
          buildCaller(caller.entry, outerContinuation),
          [],
        );

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, [
          ["callee", "caller"],
          ["caller"],
          [],
        ]);
      });

      it("enters a copy of the function's frame", () => {
        const fun = buildFunction("my_fun", () => {
          CallStack.peek().line = 12;
          CallStack.peek().hidden = true;
          return state.stack.pop();
        });

        const process = Scheduler.spawn(fun.entry, []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(fun.frame, buildFrame("my_fun"));
      });

      it("drops the frame of a function that makes a tail call", () => {
        const callee = buildFunction("callee", returnFrameNames);

        const tailCaller = buildFunction("tail_caller", () => {
          Scheduler.dropFrame();
          return callee.entry;
        });

        function callerContinuation() {
          x[0] = [x[0], frameNames()];
          return state.stack.pop();
        }

        const caller = buildFunction(
          "caller",
          buildCaller(tailCaller.entry, callerContinuation),
        );

        const process = Scheduler.spawn(caller.entry, []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, [
          ["callee", "caller"],
          ["caller"],
        ]);
      });

      it("doesn't drop anything when the top of the stack isn't a frame marker", () => {
        const fun = buildFunction("my_fun", () => {
          state.stack.push("saved");
          Scheduler.dropFrame();
          x[0] = [state.stack.pop(), frameNames()];
          return state.stack.pop();
        });

        const process = Scheduler.spawn(fun.entry, []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, ["saved", ["my_fun"]]);
      });

      it("pops the frames of the functions above the one that catches an error, and keeps its own", () => {
        let seenByCatcher = null;

        function catcher() {
          seenByCatcher = frameNames();
          return state.stack.pop();
        }

        catcher.catches = true;

        const thrower = buildFunction("thrower", () => {
          throw new HologramBoxedError(
            Type.atom("my_reason"),
            Type.atom("throw"),
          );
        });

        const middle = buildFunction(
          "middle",
          buildCaller(thrower.entry, () => {}, [1]),
        );

        const handling = buildFunction(
          "handling",
          buildCaller(middle.entry, catcher),
        );

        const process = Scheduler.spawn(
          buildCaller(handling.entry, returnFrameNames),
          [],
        );

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(seenByCatcher, ["handling"]);
        assert.deepStrictEqual(process.result, []);
      });

      it("pops the frame of a function that throws a caught error again", () => {
        let seenByCatcher = null;
        let seenByRethrower = null;

        function catcher() {
          seenByCatcher = frameNames();
          return state.stack.pop();
        }

        catcher.catches = true;

        function rethrower(_stack, _label, thrown) {
          seenByRethrower = frameNames();
          throw thrown;
        }

        rethrower.catches = true;

        const thrower = buildFunction("thrower", () => {
          throw new HologramBoxedError(
            Type.atom("my_reason"),
            Type.atom("throw"),
          );
        });

        const rethrowing = buildFunction(
          "rethrowing",
          buildCaller(thrower.entry, rethrower),
        );

        const handling = buildFunction(
          "handling",
          buildCaller(rethrowing.entry, catcher),
        );

        const process = Scheduler.spawn(handling.entry, []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(seenByRethrower, ["rethrowing", "handling"]);
        assert.deepStrictEqual(seenByCatcher, ["handling"]);
      });
    });

    describe("with client stacktraces turned on or off after the definition", () => {
      afterEach(() => {
        globalThis.Hologram.config.stacktraces = false;
      });

      // Returns the names of the frames and a copy of the stack.
      function returnStacks(stack) {
        x[0] = [frameNames(), stack.slice()];
        return stack.pop();
      }

      it("pushes no frame and no marker while they are off, and pushes both once they are on again", () => {
        globalThis.Hologram.config.stacktraces = true;
        const fun = buildFunction("my_fun", returnStacks);

        globalThis.Hologram.config.stacktraces = false;
        const processOff = Scheduler.spawn(fun.entry, []);
        const stackBefore = processOff.stack.slice();
        Scheduler.run();

        assert.strictEqual(processOff.status, "done");
        assert.deepStrictEqual(processOff.result, [[], stackBefore]);

        globalThis.Hologram.config.stacktraces = true;
        const processOn = Scheduler.spawn(fun.entry, []);
        Scheduler.run();

        assert.strictEqual(processOn.status, "done");

        const [names, stack] = processOn.result;
        assert.deepStrictEqual(names, ["my_fun"]);
        assert.strictEqual(stack.length, stackBefore.length + 1);
      });

      it("pops the frame of a function that was called before they were turned off", () => {
        globalThis.Hologram.config.stacktraces = true;
        const callee = buildFunction("callee", returnFrameNames);

        function callerContinuation() {
          x[0] = [x[0], frameNames()];
          return state.stack.pop();
        }

        const caller = buildFunction("caller", () => {
          globalThis.Hologram.config.stacktraces = false;
          state.stack.push(callerContinuation);
          return callee.entry;
        });

        function outerContinuation() {
          x[0] = [...x[0], frameNames()];
          return state.stack.pop();
        }

        const process = Scheduler.spawn(
          buildCaller(caller.entry, outerContinuation),
          [],
        );

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, [["caller"], ["caller"], []]);
      });

      it("pops no frame for a function that was called before they were turned on", () => {
        const fun = buildFunction("my_fun", () => {
          globalThis.Hologram.config.stacktraces = true;
          // Pushed straight on the call stack, so a pop the return shouldn't make would show.
          CallStack.push(buildFrame("pushed"));
          return state.stack.pop();
        });

        const process = Scheduler.spawn(
          buildCaller(fun.entry, returnFrameNames),
          [],
        );

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, ["pushed"]);
      });
    });

    describe("with untraced entries", () => {
      it("dropFrame() changes nothing", () => {
        let seenFrames = null;
        let seenStack = null;

        const process = Scheduler.spawn(() => {
          // Pushed straight on the call stack, so a pop dropFrame() shouldn't make would show.
          CallStack.push(buildFrame("pushed"));
          Scheduler.dropFrame();
          seenFrames = frameNames();
          seenStack = state.stack.slice();
          return state.stack.pop();
        }, []);

        const stackBefore = process.stack.slice();

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(seenFrames, ["pushed"]);
        assert.deepStrictEqual(seenStack, stackBefore);
      });

      it("leaves the call stack alone when an error is caught", () => {
        let seenByCatcher = null;

        function catcher() {
          seenByCatcher = frameNames();
          return state.stack.pop();
        }

        catcher.catches = true;

        const thrower = buildThrower(
          new HologramBoxedError(Type.atom("my_reason"), Type.atom("throw")),
        );

        const process = Scheduler.spawn(() => {
          // Pushed straight on the call stack, so a pop the scheduler shouldn't make would show.
          CallStack.push(buildFrame("pushed"));
          state.stack.push(catcher, CATCHER_LABEL);
          return thrower;
        }, []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(seenByCatcher, ["pushed"]);
      });
    });
  });

  describe("funEntry(), applyFunEntry() and applyEntry()", () => {
    const module = Type.atom("aaa_bbb");
    const pausable = Type.atom("pausable");
    const a = Type.atom("a");
    const b = Type.atom("b");
    const c = Type.atom("c");
    const entry = () => null;
    let pausableFun;

    beforeEach(() => {
      pausableFun = Interpreter.definePausableFunction(
        "aaa_bbb",
        "pausable",
        2,
        entry,
      );

      Interpreter.defineErlangFunction("aaa_bbb", "plain", 2, () => a);

      // Not exported, so it isn't on the module proxy.
      Interpreter.definePausableFunction("aaa_bbb", "local", 2, entry, false);

      x.push("x0", "x1", "x2");
    });

    afterEach(() => {
      delete globalThis.Erlang_Aaa_Bbb;
    });

    function assertEntry(result, registers, expectedEntry = entry) {
      assert.strictEqual(result, expectedEntry);
      assert.deepStrictEqual(x, registers);
    }

    function assertNoEntry(result) {
      assert.isNull(result);
      assert.deepStrictEqual(x, ["x0", "x1", "x2"]);
    }

    function buildCapture(functionName, arity = 2, capturedModule = module) {
      return Interpreter.buildFunctionCapture(
        capturedModule,
        Type.atom(functionName),
        arity,
      );
    }

    function buildCompiledFun(arity, env, lambda, funModule = module) {
      return Type.compiledFunction(
        funModule,
        "-my_fun/0-fun-0-",
        arity,
        0,
        12345,
        env,
        lambda,
      );
    }

    // Each case runs through funEntry() and through applyFunEntry().
    for (const [name, getEntry] of [
      ["funEntry()", (fun, args) => Scheduler.funEntry(fun, args)],
      [
        "applyFunEntry()",
        (fun, args) => Scheduler.applyFunEntry(fun, Type.list(args)),
      ],
    ]) {
      describe(name, () => {
        it("gives the entry of a compiled fun, with the env values after the args", () => {
          const fun = buildCompiledFun(1, [b, c], pausableFun);

          assertEntry(getEntry(fun, [a]), [a, b, c]);
        });

        it("gives the entry of a compiled fun with no args and no env", () => {
          const fun = buildCompiledFun(0, [], pausableFun);

          assertEntry(getEntry(fun, []), ["x0", "x1", "x2"]);
        });

        it("gives the entry of a compiled fun restored before its code was there", () => {
          const funModule = `${name}_restored`;

          const fun = buildCompiledFun(
            1,
            [b],
            Interpreter.PENDING_LAMBDA,
            Type.atom(funModule),
          );

          Interpreter.defineCompiledLambda(
            funModule,
            "-my_fun/0-fun-0-",
            2,
            0,
            12345,
            pausableFun,
          );

          assertEntry(getEntry(fun, [a]), [a, b, "x2"]);
        });

        it("gives the entry of the function a capture names", () => {
          assertEntry(getEntry(buildCapture("pausable"), [a, b]), [a, b, "x2"]);
        });

        it("gives the entry of the function of an Elixir module a capture names", () => {
          const elixirModule = Type.alias("Aaa.Bbb");

          Interpreter.maybeInitModuleProxy("Aaa.Bbb", "Elixir_Aaa_Bbb");
          globalThis.Elixir_Aaa_Bbb["pausable/2"] = pausableFun;

          try {
            const fun = buildCapture("pausable", 2, elixirModule);
            assertEntry(getEntry(fun, [a, b]), [a, b, "x2"]);
          } finally {
            delete globalThis.Elixir_Aaa_Bbb;
          }
        });

        it("gives the entry of the function a capture of erlang:apply/2,3 calls", () => {
          const fun = buildCompiledFun(1, [c], pausableFun);
          const applyFun = buildCapture("apply", 2, Type.atom("erlang"));
          const applyMfa = buildCapture("apply", 3, Type.atom("erlang"));

          assertEntry(getEntry(applyFun, [fun, Type.list([a])]), [a, c, "x2"]);

          assertEntry(
            getEntry(applyMfa, [module, pausable, Type.list([b, a])]),
            [b, a, "x2"],
          );
        });

        it("gives null for a bad call or a plain function behind a capture of erlang:apply/2,3", () => {
          const applyFun = buildCapture("apply", 2, Type.atom("erlang"));
          const applyMfa = buildCapture("apply", 3, Type.atom("erlang"));
          const args = Type.list([a, b]);

          assertNoEntry(getEntry(applyFun, [a, args]));
          assertNoEntry(getEntry(applyFun, [buildCapture("plain"), args]));
          assertNoEntry(getEntry(applyMfa, [module, pausable, a]));
          assertNoEntry(getEntry(applyMfa, [module, Type.atom("plain"), args]));
        });

        it("gives the scheduler's block for a capture of erlang:yield/0", () => {
          const fun = buildCapture("yield", 0, Type.atom("erlang"));

          assert.strictEqual(getEntry(fun, []), Scheduler.yieldWithFrame);
        });

        it("gives the scheduler's block for a capture of erlang:hibernate/3", () => {
          const fun = buildCapture("hibernate", 3, Type.atom("erlang"));

          assertEntry(getEntry(fun, [a, b, c]), [a, b, c], Scheduler.hibernate);
        });

        it("gives null for a plain compiled fun", () => {
          assertNoEntry(
            getEntry(
              buildCompiledFun(1, [b], () => a),
              [a],
            ),
          );
        });

        it("gives null for a compiled fun without code", () => {
          const fun = buildCompiledFun(
            1,
            [b],
            Interpreter.PENDING_LAMBDA,
            Type.atom("no_code"),
          );

          assertNoEntry(getEntry(fun, [a]));
        });

        it("gives null for a compiled fun of another version of its module", () => {
          const funModule = `${name}_versions`;

          const fun = buildCompiledFun(
            1,
            [b],
            Interpreter.PENDING_LAMBDA,
            Type.atom(funModule),
          );

          Interpreter.defineCompiledLambda(
            funModule,
            "-my_fun/0-fun-0-",
            2,
            0,
            67890,
            pausableFun,
          );

          assertNoEntry(getEntry(fun, [a]));
        });

        it("gives null for a capture of a plain function", () => {
          assertNoEntry(getEntry(buildCapture("plain"), [a, b]));
        });

        it("gives null for a capture of a function that isn't exported", () => {
          assertNoEntry(getEntry(buildCapture("local"), [a, b]));
        });

        it("gives null for a capture of a missing function", () => {
          assertNoEntry(getEntry(buildCapture("missing"), [a, b]));
        });

        it("gives null for a capture of a function of a missing module", () => {
          const fun = buildCapture("pausable", 2, Type.atom("missing_module"));

          assertNoEntry(getEntry(fun, [a, b]));
        });

        it("gives null for a wrong number of args", () => {
          const fun = buildCompiledFun(1, [b], pausableFun);

          assertNoEntry(getEntry(fun, []));
          assertNoEntry(getEntry(fun, [a, b]));
          assertNoEntry(getEntry(buildCapture("pausable"), [a]));
        });

        it("gives null for a term that isn't a fun", () => {
          assertNoEntry(getEntry(a, [a, b]));
          assertNoEntry(getEntry(Type.tuple([module, pausable]), [a, b]));
        });
      });
    }

    it("applyFunEntry() gives null for args that aren't a proper list", () => {
      const fun = buildCapture("pausable");

      assertNoEntry(Scheduler.applyFunEntry(fun, a));
      assertNoEntry(Scheduler.applyFunEntry(fun, Type.improperList([a, b])));
    });

    describe("applyEntry()", () => {
      const args = Type.list([a, b]);

      // The entry for apply(erlang, apply, [...applyArgs]).
      function applyApplyEntry(...applyArgs) {
        return Scheduler.applyEntry(
          Type.atom("erlang"),
          Type.atom("apply"),
          Type.list(applyArgs),
        );
      }

      it("gives the entry of an exported function", () => {
        assertEntry(Scheduler.applyEntry(module, pausable, args), [a, b, "x2"]);
      });

      it("gives the entry of the function erlang:apply/2,3 calls", () => {
        const fun = buildCapture("pausable");
        const reversedArgs = Type.list([b, a]);

        assertEntry(applyApplyEntry(fun, args), [a, b, "x2"]);

        assertEntry(applyApplyEntry(module, pausable, reversedArgs), [
          b,
          a,
          "x2",
        ]);
      });

      it("gives the entry of the function nested erlang:apply/2,3 calls end in", () => {
        const innerArgs = Type.list([buildCapture("pausable"), args]);

        assertEntry(
          applyApplyEntry(Type.atom("erlang"), Type.atom("apply"), innerArgs),
          [a, b, "x2"],
        );
      });

      it("gives null for a plain function", () => {
        assertNoEntry(Scheduler.applyEntry(module, Type.atom("plain"), args));
      });

      it("gives null for a plain function erlang:apply/2,3 calls", () => {
        assertNoEntry(applyApplyEntry(buildCapture("plain"), args));
        assertNoEntry(applyApplyEntry(module, Type.atom("plain"), args));
      });

      it("gives null for a bad call erlang:apply/2,3 makes", () => {
        const fun = buildCapture("pausable");
        const improperList = Type.improperList([a, b]);

        assertNoEntry(applyApplyEntry(a, args));
        assertNoEntry(applyApplyEntry(fun, improperList));
        assertNoEntry(applyApplyEntry(fun, Type.list([a])));
        assertNoEntry(applyApplyEntry(a, pausable, args));
        assertNoEntry(applyApplyEntry(Type.integer(1), pausable, args));
        assertNoEntry(applyApplyEntry(module, Type.atom("missing"), args));
        assertNoEntry(applyApplyEntry(module, pausable, improperList));
      });

      it("gives null for more than 1023 args", () => {
        const entryFor = (count) =>
          Scheduler.applyEntry(
            module,
            Type.atom("many"),
            Type.list(Array(count).fill(a)),
          );

        for (const arity of [1023, 1024]) {
          Interpreter.definePausableFunction("aaa_bbb", "many", arity, entry);
        }

        assertNoEntry(entryFor(1024));
        assert.isNotNull(entryFor(1023));
      });

      it("gives null for erlang:apply with another number of args", () => {
        assertNoEntry(applyApplyEntry());
        assertNoEntry(applyApplyEntry(buildCapture("pausable")));
        assertNoEntry(applyApplyEntry(module, pausable, args, args));
      });

      it("gives the entry of another module's own apply/2", () => {
        Interpreter.definePausableFunction("aaa_bbb", "apply", 2, entry);

        assertEntry(Scheduler.applyEntry(module, Type.atom("apply"), args), [
          a,
          b,
          "x2",
        ]);
      });

      it("gives the scheduler's block for erlang:yield/0", () => {
        const yieldArgs = [
          Type.atom("erlang"),
          Type.atom("yield"),
          Type.list(),
        ];

        assert.strictEqual(
          Scheduler.applyEntry(...yieldArgs),
          Scheduler.yieldWithFrame,
        );

        assert.strictEqual(
          applyApplyEntry(...yieldArgs),
          Scheduler.yieldWithFrame,
        );
      });

      it("gives the scheduler's block for erlang:hibernate/3, with the args loaded", () => {
        const hibernateArgs = [
          Type.atom("erlang"),
          Type.atom("hibernate"),
          Type.list([a, b, c]),
        ];

        for (const getEntry of [Scheduler.applyEntry, applyApplyEntry]) {
          assertEntry(
            getEntry(...hibernateArgs),
            [a, b, c],
            Scheduler.hibernate,
          );
        }
      });

      it("gives the scheduler's block for file:format_error/1, with the args loaded", () => {
        const formatErrorArgs = [
          Type.atom("file"),
          Type.atom("format_error"),
          Type.list([a]),
        ];

        for (const getEntry of [Scheduler.applyEntry, applyApplyEntry]) {
          assertEntry(
            getEntry(...formatErrorArgs),
            [a, "x1", "x2"],
            Scheduler.formatFileError,
          );
        }
      });

      it("gives the scheduler's blocks for the error_handler functions, with the args loaded", () => {
        for (const [functionName, block] of [
          ["undefined_function", Scheduler.undefinedFunction],
          ["undefined_lambda", Scheduler.undefinedLambda],
        ]) {
          const errorHandlerArgs = [
            Type.atom("error_handler"),
            Type.atom(functionName),
            Type.list([a, b, c]),
          ];

          for (const getEntry of [Scheduler.applyEntry, applyApplyEntry]) {
            assertEntry(getEntry(...errorHandlerArgs), [a, b, c], block);
          }
        }
      });

      it("gives null for erlang:hibernate/3 when the client doesn't have its port", () => {
        const port = Erlang["hibernate/3"];
        delete Erlang["hibernate/3"];

        try {
          assertNoEntry(
            Scheduler.applyEntry(
              Type.atom("erlang"),
              Type.atom("hibernate"),
              Type.list([a, b, c]),
            ),
          );
        } finally {
          Erlang["hibernate/3"] = port;
        }
      });

      it("gives null for erlang:yield/0 when the client doesn't have its port", () => {
        const port = Erlang["yield/0"];
        delete Erlang["yield/0"];

        try {
          assertNoEntry(
            Scheduler.applyEntry(
              Type.atom("erlang"),
              Type.atom("yield"),
              Type.list(),
            ),
          );
        } finally {
          Erlang["yield/0"] = port;
        }
      });

      it("gives null for erlang:yield with another number of args", () => {
        assertNoEntry(
          Scheduler.applyEntry(Type.atom("erlang"), Type.atom("yield"), args),
        );
      });

      it("gives the entry of another module's own yield/0", () => {
        Interpreter.definePausableFunction("aaa_bbb", "yield", 0, entry);

        assertEntry(
          Scheduler.applyEntry(module, Type.atom("yield"), Type.list()),
          ["x0", "x1", "x2"],
        );
      });

      it("gives null for a function that isn't exported", () => {
        assertNoEntry(Scheduler.applyEntry(module, Type.atom("local"), args));
      });

      it("gives null for a missing function", () => {
        assertNoEntry(Scheduler.applyEntry(module, Type.atom("missing"), args));

        assertNoEntry(
          Scheduler.applyEntry(module, pausable, Type.list([a, b, c])),
        );
      });

      it("gives null for a missing module", () => {
        assertNoEntry(
          Scheduler.applyEntry(Type.atom("missing_module"), pausable, args),
        );
      });

      describe("for a module with an undefined function handler", () => {
        const handler = "$handle_undefined_function";
        const handlerEntry = () => null;

        const register = () =>
          Interpreter.defineUndefinedFunctionHandler("aaa_bbb", [
            `${handler}/2`,
            "not_bundled/2",
            "pausable/2",
            "plain/2",
          ]);

        function defineHandler(handlerCode = handlerEntry) {
          Interpreter.definePausableFunction(
            "aaa_bbb",
            handler,
            2,
            handlerCode,
          );
        }

        // Runs apply(aaa_bbb, functionName, [a, b]) in a process of its own.
        function startApply(functionName) {
          return Scheduler.start(
            {
              entry: () =>
                Scheduler.apply(module, Type.atom(functionName), args),
            },
            [],
          );
        }

        it("gives the handler's entry for a missing function", () => {
          defineHandler();
          register();

          assertEntry(
            Scheduler.applyEntry(module, Type.atom("missing"), args),
            [Type.atom("missing"), args, "x2"],
            handlerEntry,
          );
        });

        it("gives the handler's entry for a missing function with no args", () => {
          defineHandler();
          register();

          assertEntry(
            Scheduler.applyEntry(module, Type.atom("missing"), Type.list()),
            [Type.atom("missing"), Type.list(), "x2"],
            handlerEntry,
          );
        });

        it("gives the handler's entry for a private function on the module proxy", () => {
          Interpreter.defineNotImplementedErlangFunction("aaa_bbb", "priv", 2);
          defineHandler();
          register();

          assertEntry(
            Scheduler.applyEntry(module, Type.atom("priv"), args),
            [Type.atom("priv"), args, "x2"],
            handlerEntry,
          );
        });

        it("gives the handler's entry for a capture of a missing function", () => {
          defineHandler();
          register();

          assertEntry(
            Scheduler.funEntry(buildCapture("missing"), [a, b]),
            [Type.atom("missing"), args, "x2"],
            handlerEntry,
          );
        });

        it("gives the entry of an exported function", () => {
          defineHandler();
          register();

          assertEntry(Scheduler.applyEntry(module, pausable, args), [
            a,
            b,
            "x2",
          ]);
        });

        it("gives the entry of a function that only the client exports", () => {
          defineHandler();
          Interpreter.definePausableFunction("aaa_bbb", "extra", 2, entry);
          register();

          assertEntry(Scheduler.applyEntry(module, Type.atom("extra"), args), [
            a,
            b,
            "x2",
          ]);
        });

        it("gives null for a function that is exported but not on the page", () => {
          defineHandler();
          register();

          assertNoEntry(
            Scheduler.applyEntry(module, Type.atom("not_bundled"), args),
          );
        });

        it("gives null for a missing function when the exports aren't registered", () => {
          defineHandler();

          assertNoEntry(
            Scheduler.applyEntry(module, Type.atom("missing"), args),
          );
        });

        it("gives null for a handler that can't pause, which the plain call runs", () => {
          Interpreter.defineErlangFunction(
            "aaa_bbb",
            handler,
            2,
            (name, handlerArgs) => Type.tuple([name, handlerArgs]),
          );

          register();

          assertNoEntry(
            Scheduler.applyEntry(module, Type.atom("missing"), args),
          );

          assert.deepStrictEqual(
            startApply("missing"),
            Type.tuple([Type.atom("missing"), args]),
          );
        });

        describe("leaves only the handler's frame in the stack trace", () => {
          const raiseError = () => {
            throw new HologramBoxedError(Type.atom("my_reason"));
          };

          beforeEach(() => {
            globalThis.Hologram.config.stacktraces = true;
          });

          afterEach(() => {
            globalThis.Hologram.config.stacktraces = false;
          });

          for (const [handlerKind, define] of [
            ["can pause", () => defineHandler(raiseError)],
            [
              "can't pause",
              () =>
                Interpreter.defineErlangFunction(
                  "aaa_bbb",
                  handler,
                  2,
                  raiseError,
                ),
            ],
          ]) {
            for (const [callKind, start] of [
              ["apply()", () => startApply("missing")],
              [
                "the entry block from the module proxy",
                () =>
                  Scheduler.start(globalThis.Erlang_Aaa_Bbb["missing/2"], [
                    a,
                    b,
                  ]),
              ],
            ]) {
              it(`when it ${handlerKind} and is reached through ${callKind}`, () => {
                define();
                register();

                let error = null;

                try {
                  start();
                } catch (thrown) {
                  error = thrown;
                }

                assert.deepStrictEqual(
                  error.stacktrace
                    .filter((frame) => !frame.hidden)
                    .map((frame) => frame.function),
                  [handler],
                );
              });
            }
          }
        });

        it("runs a handler that receives a message", async () => {
          let process = null;
          const receive = receiver(() => true);

          defineHandler(() => {
            process = Scheduler.current();
            return receive;
          });

          register();

          const result = startApply("missing");

          assert.instanceOf(result, Promise);

          Scheduler.send(process.pid, c);

          assert.deepStrictEqual(await result, c);
        });
      });

      describe("in a process with an error handler of its own", () => {
        const handlerEntry = () => null;
        const missing = Type.atom("missing");

        function defineErrorHandler(functionName, code = handlerEntry) {
          Interpreter.definePausableFunction(
            "aaa_handler",
            functionName,
            3,
            code,
          );
        }

        function setErrorHandler() {
          Scheduler.current().flags = new Map([
            ["error_handler", Type.atom("aaa_handler")],
          ]);
        }

        function buildPendingFun(funModule = "aaa_no_code") {
          return buildCompiledFun(
            1,
            [b],
            Interpreter.PENDING_LAMBDA,
            Type.atom(funModule),
          );
        }

        // Runs the block in a process of its own, with the error handler set.
        function startWithErrorHandler(block) {
          return Scheduler.start(
            {
              entry: () => {
                setErrorHandler();
                return block();
              },
            },
            [],
          );
        }

        afterEach(() => {
          delete globalThis.Erlang_Aaa_Handler;
          Scheduler.reset();
        });

        it("gives the entry of undefined_function/3 for a missing function", () => {
          defineErrorHandler("undefined_function");
          setErrorHandler();

          assertEntry(
            Scheduler.applyEntry(module, missing, args),
            [module, missing, args],
            handlerEntry,
          );
        });

        it("gives the entry of undefined_function/3 for a missing module", () => {
          const missingModule = Type.atom("missing_module");

          defineErrorHandler("undefined_function");
          setErrorHandler();

          assertEntry(
            Scheduler.applyEntry(missingModule, pausable, args),
            [missingModule, pausable, args],
            handlerEntry,
          );
        });

        it("gives the entry of undefined_function/3 for a private function on the module proxy", () => {
          const priv = Type.atom("priv");

          Interpreter.defineNotImplementedErlangFunction("aaa_bbb", "priv", 2);
          defineErrorHandler("undefined_function");
          setErrorHandler();

          assertEntry(
            Scheduler.applyEntry(module, priv, args),
            [module, priv, args],
            handlerEntry,
          );
        });

        it("gives the entry of undefined_function/3 for a capture of a missing function", () => {
          defineErrorHandler("undefined_function");
          setErrorHandler();

          assertEntry(
            Scheduler.funEntry(buildCapture("missing"), [a, b]),
            [module, missing, args],
            handlerEntry,
          );
        });

        it("gives the entry of undefined_function/3 rather than of the module's own handler", () => {
          Interpreter.definePausableFunction(
            "aaa_bbb",
            "$handle_undefined_function",
            2,
            entry,
          );

          Interpreter.defineUndefinedFunctionHandler("aaa_bbb", [
            "$handle_undefined_function/2",
          ]);

          defineErrorHandler("undefined_function");
          setErrorHandler();

          assertEntry(
            Scheduler.applyEntry(module, missing, args),
            [module, missing, args],
            handlerEntry,
          );
        });

        it("gives the entry of an exported function", () => {
          defineErrorHandler("undefined_function");
          setErrorHandler();

          assertEntry(Scheduler.applyEntry(module, pausable, args), [
            a,
            b,
            "x2",
          ]);
        });

        it("gives the entry of undefined_lambda/3 for a fun whose code isn't on the page", () => {
          const fun = buildPendingFun();

          defineErrorHandler("undefined_lambda");
          setErrorHandler();

          assertEntry(
            Scheduler.funEntry(fun, [a]),
            [Type.atom("aaa_no_code"), fun, Type.list([a])],
            handlerEntry,
          );
        });

        it("gives null when the error handler doesn't have the function or isn't on the page", () => {
          setErrorHandler();

          assertNoEntry(Scheduler.applyEntry(module, missing, args));
          assertNoEntry(Scheduler.funEntry(buildPendingFun(), [a]));

          defineErrorHandler("other");

          assertNoEntry(Scheduler.applyEntry(module, missing, args));
          assertNoEntry(Scheduler.funEntry(buildPendingFun(), [a]));
        });

        it("raises undef for a private function on the module proxy when the error handler can't answer", () => {
          Interpreter.defineNotImplementedErlangFunction("aaa_bbb", "priv", 2);

          assertBoxedError(
            () =>
              startWithErrorHandler(() =>
                Scheduler.apply(module, Type.atom("priv"), args),
              ),
            "UndefinedFunctionError",
            /^function :aaa_bbb\.priv\/2 is undefined or private\. The process's error handler, :aaa_handler, has no undefined_function\/3 on the page\./,
          );
        });

        for (const [name, call] of [
          ["callFun()", () => Scheduler.callFun(buildPendingFun(), [a])],
          [
            "callFunLast()",
            () => Scheduler.callFunLast(buildPendingFun(), [a]),
          ],
          [
            "applyFun()",
            () => Scheduler.applyFun(buildPendingFun(), Type.list([a])),
          ],
          [
            "applyFunLast()",
            () => {
              Interpreter.markTailCall();
              return Scheduler.applyFunLast(buildPendingFun(), Type.list([a]));
            },
          ],
        ]) {
          it(`raises undef with the caller on top in ${name} when the error handler has no undefined_lambda/3`, () => {
            const frame = {
              module: "aaa_bbb",
              moduleIsAtom: true,
              function: "caller",
              arityOrArgs: 0,
              file: null,
              line: null,
              errorInfo: null,
              hidden: false,
            };

            let error = null;
            let wasHidden = null;

            startWithErrorHandler(() => {
              CallStack.push(frame);

              try {
                call();
              } catch (raised) {
                error = raised;
                wasHidden = frame.hidden;
              } finally {
                CallStack.pop();
              }

              return state.stack.pop();
            });

            assert.isFalse(wasHidden);
            assert.equal(error.stacktrace[0].function, "caller");

            assert.isTrue(error.stacktrace.every((entry) => !entry.fun));

            assert.include(error.message, "has no undefined_lambda/3");
          });
        }

        it("runs an error handler that can't pause", () => {
          for (const functionName of [
            "undefined_function",
            "undefined_lambda",
          ]) {
            Interpreter.defineErlangFunction(
              "aaa_handler",
              functionName,
              3,
              (...handlerArgs) => Type.tuple(handlerArgs),
            );
          }

          const fun = buildPendingFun();

          assert.deepStrictEqual(
            startWithErrorHandler(() => Scheduler.apply(module, missing, args)),
            Type.tuple([module, missing, args]),
          );

          assert.deepStrictEqual(
            startWithErrorHandler(() => Scheduler.callFun(fun, [a])),
            Type.tuple([Type.atom("aaa_no_code"), fun, Type.list([a])]),
          );
        });

        for (const [name, functionName, call] of [
          [
            "undefined_function/3 through apply()",
            "undefined_function",
            () => Scheduler.apply(module, missing, args),
          ],
          [
            "undefined_function/3 through the entry block of a missing module's function",
            "undefined_function",
            () => {
              x[0] = a;

              return Interpreter.missingModule("missing_module")[
                "my_fun/1"
              ].entry();
            },
          ],
          [
            "undefined_lambda/3 through callFun()",
            "undefined_lambda",
            () => Scheduler.callFun(buildPendingFun(), [a]),
          ],
          [
            "undefined_lambda/3 through callFunLast()",
            "undefined_lambda",
            () => Scheduler.callFunLast(buildPendingFun(), [a]),
          ],
        ]) {
          it(`lets the error handler receive a message in ${name}`, async () => {
            let process = null;
            const receive = receiver(() => true);

            defineErrorHandler(functionName, () => {
              process = Scheduler.current();
              return receive;
            });

            const result = startWithErrorHandler(call);

            assert.instanceOf(result, Promise);

            Scheduler.send(process.pid, c);

            assert.deepStrictEqual(await result, c);
          });
        }

        it("isn't used by a process that the process spawns", () => {
          let spawnedEntry;
          let ownEntry;

          defineErrorHandler("undefined_function");

          startWithErrorHandler(() => {
            Scheduler.spawn(() => {
              spawnedEntry = Scheduler.applyEntry(module, missing, args);
              return state.stack.pop();
            }, []);

            ownEntry = Scheduler.applyEntry(module, missing, args);
            return state.stack.pop();
          });

          Scheduler.run();

          assert.strictEqual(ownEntry, handlerEntry);
          assert.isNull(spawnedEntry);
        });
      });

      it("gives null for a module or a function that isn't an atom", () => {
        const integer = Type.integer(1);

        assertNoEntry(Scheduler.applyEntry(integer, pausable, args));
        assertNoEntry(Scheduler.applyEntry(module, integer, args));
      });

      it("gives null for args that aren't a proper list", () => {
        const improperList = Type.improperList([a, b]);

        assertNoEntry(Scheduler.applyEntry(module, pausable, a));
        assertNoEntry(Scheduler.applyEntry(module, pausable, improperList));
      });
    });
  });

  describe("enterFunction()", () => {
    const a = Type.integer(1);
    const b = Type.integer(2);
    const continuation = () => null;
    const x = state.x;

    beforeEach(() => {
      x.length = 0;
      state.stack = ["saved", continuation];
    });

    afterEach(() => {
      state.stack = null;
      x.length = 0;
    });

    it("gives the entry block of a function that can pause, with the args loaded", () => {
      const fun = () => assert.fail("the plain function was called");
      fun.entry = () => null;

      assert.strictEqual(Scheduler.enterFunction(fun, [a, b]), fun.entry);
      assert.deepStrictEqual(x, [a, b]);
      assert.deepStrictEqual(state.stack, ["saved", continuation]);
    });

    it("calls a function that can't pause and gives the continuation", () => {
      const fun = (...args) => Type.tuple(args);

      assert.strictEqual(Scheduler.enterFunction(fun, [a, b]), continuation);
      assert.deepStrictEqual(x, [Type.tuple([a, b])]);
      assert.deepStrictEqual(state.stack, ["saved"]);
    });
  });

  describe("dynamic calls", () => {
    const module = Type.atom("aaa_bbb");
    const a = Type.atom("a");
    const b = Type.atom("b");
    const c = Type.atom("c");
    const entry = () => null;
    const continuation = () => null;

    beforeEach(() => {
      Interpreter.definePausableFunction("aaa_bbb", "pausable", 2, entry);

      Interpreter.defineErlangFunction("aaa_bbb", "plain", 2, (arg1, arg2) =>
        Type.tuple([arg2, arg1]),
      );

      // The calls run inside a block, which finds the caller's continuation on the stack.
      state.stack = ["saved", continuation];

      // Turned on after the definitions, so that the entry blocks are the bare code.
      globalThis.Hologram.config.stacktraces = true;
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;
      state.stack = null;
      delete globalThis.Erlang_Aaa_Bbb;
    });

    function buildCapture(functionName) {
      return Interpreter.buildFunctionCapture(
        module,
        Type.atom(functionName),
        2,
      );
    }

    function buildCompiledFun(arity, env, lambda) {
      return Type.compiledFunction(
        module,
        "-my_fun/0-fun-0-",
        arity,
        0,
        12345,
        env,
        lambda,
      );
    }

    // Puts a frame and its marker on the stacks, as the entry of the calling function does.
    function enterCaller() {
      Scheduler.tracedEntry(buildFrame("caller"), () => null)(state.stack);
    }

    const cases = [
      [
        "callFun",
        (caller, functionName, args) =>
          Scheduler[caller](buildCapture(functionName), args),
      ],
      [
        "applyFun",
        (caller, functionName, args) =>
          Scheduler[caller](buildCapture(functionName), Type.list(args)),
      ],
      [
        "apply",
        (caller, functionName, args) =>
          Scheduler[caller](module, Type.atom(functionName), Type.list(args)),
      ],
    ];

    for (const [name, call] of cases) {
      for (const caller of [name, `${name}Last`]) {
        describe(`${caller}()`, () => {
          it("returns the entry of a function that can pause, with the args in the registers", () => {
            assert.strictEqual(call(caller, "pausable", [a, b]), entry);
            assert.deepStrictEqual(x, [a, b]);
            assert.deepStrictEqual(state.stack, ["saved", continuation]);
          });

          it("returns the continuation after the call of a plain function, with the result in x0", () => {
            assert.strictEqual(call(caller, "plain", [a, b]), continuation);
            assert.deepStrictEqual(x, [Type.tuple([b, a])]);
            assert.deepStrictEqual(state.stack, ["saved"]);
          });

          it("returns the label on top of the stack after the call of a plain function", () => {
            state.stack.push(3);

            assert.strictEqual(call(caller, "plain", [a, b]), 3);
            assert.deepStrictEqual(state.stack, ["saved", continuation]);
          });

          it("raises for a missing function, with nothing changed", () => {
            assertBoxedError(
              () => call(caller, "missing", [a, b]),
              "UndefinedFunctionError",
              "function :aaa_bbb.missing/2 is undefined or private",
            );

            assert.deepStrictEqual(x, []);
            assert.deepStrictEqual(state.stack, ["saved", continuation]);
          });
        });
      }

      describe(`${name}() in a function with a frame`, () => {
        it("keeps the caller's frame for a function that can pause", () => {
          enterCaller();
          const stackBefore = state.stack.slice();

          assert.strictEqual(call(name, "pausable", [a, b]), entry);
          assert.deepStrictEqual(state.stack, stackBefore);
          assert.strictEqual(CallStack.peek().function, "caller");
          assert.isFalse(CallStack.peek().hidden);
        });
      });

      describe(`${name}Last() in a function with a frame`, () => {
        it("drops the caller's frame before a function that can pause", () => {
          enterCaller();

          assert.strictEqual(call(`${name}Last`, "pausable", [a, b]), entry);
          assert.deepStrictEqual(state.stack, ["saved", continuation]);
          assert.deepStrictEqual(CallStack.snapshot(), []);
        });

        it("returns through the frame marker after the call of a plain function", () => {
          enterCaller();

          const marker = call(`${name}Last`, "plain", [a, b]);

          assert.deepStrictEqual(state.stack, ["saved", continuation]);
          assert.strictEqual(marker(state.stack), continuation);
          assert.deepStrictEqual(CallStack.snapshot(), []);
        });
      });
    }

    for (const caller of ["callFun", "callFunLast"]) {
      describe(`${caller}()`, () => {
        it("puts the env values of a compiled fun after the args", () => {
          const fun = buildCompiledFun(
            1,
            [b, c],
            globalThis.Erlang_Aaa_Bbb["pausable/2"],
          );

          assert.strictEqual(Scheduler[caller](fun, [a]), entry);
          assert.deepStrictEqual(x, [a, b, c]);
        });

        it("calls a compiled fun that can't pause and has no env values", () => {
          const fun = buildCompiledFun(2, [], (...args) => Type.tuple(args));

          assert.strictEqual(Scheduler[caller](fun, [a, b]), continuation);
          assert.deepStrictEqual(x, [Type.tuple([a, b])]);
          assert.deepStrictEqual(state.stack, ["saved"]);
        });

        it("calls a compiled fun that can't pause with the env values after the args", () => {
          const fun = buildCompiledFun(1, [b, c], (...args) =>
            Type.tuple(args),
          );

          assert.strictEqual(Scheduler[caller](fun, [a]), continuation);
          assert.deepStrictEqual(x, [Type.tuple([a, b, c])]);
          assert.deepStrictEqual(state.stack, ["saved"]);
        });

        it("raises undef for a compiled fun whose code isn't on the page", () => {
          const fun = buildCompiledFun(1, [], Interpreter.PENDING_LAMBDA);

          assertBoxedError(
            () => Scheduler[caller](fun, [a]),
            "UndefinedFunctionError",
            "undefined function",
          );

          assert.deepStrictEqual(state.stack, ["saved", continuation]);
        });

        it("raises for a compiled fun that can't pause when code it calls waits", () => {
          const fun = buildCompiledFun(1, [], () =>
            Scheduler.callEntry(() => Scheduler.waitForMessage(null), []),
          );

          assertBoxedError(
            () => Scheduler[caller](fun, [a]),
            "Hologram.MisuseError",
            buildCantWaitHereErrorMsg("wait for a message"),
          );

          assert.deepStrictEqual(state.stack, ["saved", continuation]);
        });

        it("raises for a term that isn't a fun and for a wrong number of args", () => {
          enterCaller();

          assertBoxedError(
            () => Scheduler[caller](a, []),
            "BadFunctionError",
            "expected a function, got: :a",
          );

          assertBoxedError(
            () => Scheduler[caller](buildCapture("pausable"), [a]),
            "BadArityError",
            "&:aaa_bbb.pausable/2 with arity 2 called with 1 argument (:a)",
          );

          // The BEAM raises both from the calling function.
          assert.isFalse(CallStack.peek().hidden);
        });

        it("checks the fun once", () => {
          const checkSpy = sinon.spy(Interpreter, "canCallFun");

          Scheduler[caller](buildCapture("pausable"), [a, b]);
          sinon.assert.calledOnce(checkSpy);

          checkSpy.resetHistory();

          Scheduler[caller](
            syncFunFixture(["p"], () => a),
            [b],
          );

          sinon.assert.calledOnce(checkSpy);
        });
      });
    }

    it("apply() enters the scheduler's block for erlang:yield/0", () => {
      const args = [Type.atom("erlang"), Type.atom("yield"), Type.list()];

      assert.strictEqual(Scheduler.apply(...args), Scheduler.yieldWithFrame);
    });

    it("callFunLast() hides the caller's frame while a plain fun runs, unlike callFun()", () => {
      enterCaller();
      const fun = syncFunFixture(["p"], () =>
        CallStack.peek().hidden ? a : b,
      );

      state.stack.push(continuation);
      Scheduler.callFun(fun, [c]);
      assert.deepStrictEqual(x, [b]);

      Scheduler.callFunLast(fun, [c]);
      assert.deepStrictEqual(x, [a]);
    });

    it("callFunLast() hides the caller's frame when the fun's code isn't on the page, unlike callFun()", () => {
      const fun = buildCompiledFun(1, [], Interpreter.PENDING_LAMBDA);

      enterCaller();

      assert.throw(() => Scheduler.callFun(fun, [a]));
      assert.isFalse(CallStack.peek().hidden);

      assert.throw(() => Scheduler.callFunLast(fun, [a]));
      assert.isTrue(CallStack.peek().hidden);
    });
  });

  describe("call stacks", () => {
    it("gives a spawned process its own call stack", () => {
      const outsideFrame = buildFrame("outside");
      CallStack.push(outsideFrame);

      let seen = null;

      function inspector() {
        seen = CallStack.snapshot();
        return state.stack.pop();
      }

      Scheduler.spawn(inspector, []);
      Scheduler.run();

      assert.deepStrictEqual(seen, []);
      assert.deepStrictEqual(CallStack.snapshot(), [outsideFrame]);
    });

    it("keeps a paused process's frames until it resumes, hidden from other processes", () => {
      const frameA = buildFrame("a");
      let seenOnResume = null;

      function afterPause() {
        seenOnResume = CallStack.snapshot();
        CallStack.pop();
        return state.stack.pop();
      }

      function pushThenPause() {
        CallStack.push(frameA);
        return Scheduler.pause(afterPause);
      }

      const pausing = Scheduler.spawn(pushThenPause, []);
      Scheduler.run();

      assert.deepStrictEqual(pausing.frames, [frameA]);
      assert.deepStrictEqual(CallStack.snapshot(), []);

      let seenInBetween = null;

      function inspector() {
        seenInBetween = CallStack.snapshot();
        return state.stack.pop();
      }

      Scheduler.spawn(inspector, []);
      Scheduler.resume(pausing);
      Scheduler.run();

      assert.deepStrictEqual(seenInBetween, []);
      assert.deepStrictEqual(seenOnResume, [frameA]);
      assert.strictEqual(pausing.status, "done");
      assert.deepStrictEqual(CallStack.snapshot(), []);
    });

    it("leaves the outside call stack as it was after the loop", () => {
      const outsideFrame = buildFrame("outside");
      CallStack.push(outsideFrame);

      function pushThenReturn() {
        CallStack.push(buildFrame("inside"));
        return state.stack.pop();
      }

      Scheduler.spawn(pushThenReturn, []);
      Scheduler.run();

      assert.deepStrictEqual(CallStack.snapshot(), [outsideFrame]);
    });

    it("leaves the outside call stack as it was when a process fails", () => {
      const outsideFrame = buildFrame("outside");
      CallStack.push(outsideFrame);

      function pushThenThrow() {
        CallStack.push(buildFrame("inside"));
        throw new Error("boom");
      }

      const process = Scheduler.spawn(pushThenThrow, []);
      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.deepStrictEqual(CallStack.snapshot(), [outsideFrame]);
    });

    it("drops the call stack of a process that ended", () => {
      const done = Scheduler.spawn(identity, []);

      function thrower() {
        throw new Error("boom");
      }

      const failed = Scheduler.spawn(thrower, []);
      Scheduler.run();

      assert.isNull(done.frames);
      assert.isNull(failed.frames);
    });
  });

  describe("global names of ended processes", () => {
    const name1 = Type.atom("my_name_1");
    const name2 = Type.atom("my_name_2");

    // Spawns a process that takes both names and then runs the given block.
    function spawnNamed(next) {
      return Scheduler.spawn(() => {
        const pid = Scheduler.current().pid;
        GlobalNames.register(name1, pid);
        GlobalNames.register(name2, pid);

        return next;
      }, []);
    }

    function assertFree() {
      assert.isNull(GlobalNames.lookup(name1));
      assert.isNull(GlobalNames.lookup(name2));
      assert.strictEqual(GlobalNames.byPid.size, 0);
    }

    it("frees all names of a process that is done", () => {
      const process = spawnNamed(pauser);
      Scheduler.run();

      assert.strictEqual(GlobalNames.lookup(name1), process.pid);
      assert.strictEqual(GlobalNames.lookup(name2), process.pid);

      Scheduler.resume(process);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assertFree();
    });

    it("frees the names of a process that failed", () => {
      const process = spawnNamed(buildThrower(new Error("my error")));
      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assertFree();
    });

    it("frees the names of a process that was killed", () => {
      const process = spawnNamed(pauser);
      Scheduler.run();

      Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("kill"), "exit");

      assert.strictEqual(process.status, "exited");
      assertFree();
    });

    it("keeps the names of other processes", () => {
      const rootName = Type.atom("root_name");
      GlobalNames.register(rootName, ERTS.INIT_PID);

      spawnNamed(identity);
      Scheduler.run();

      assert.deepStrictEqual(GlobalNames.names(), [rootName]);
    });
  });

  describe("global locks of ended processes", () => {
    const requester1 = Type.atom("my_requester_1");
    const requester2 = Type.atom("my_requester_2");
    const resource = Type.atom("my_resource");

    // Spawns a process that takes the lock and then runs the given block.
    function spawnLocking(next) {
      return Scheduler.spawn(() => {
        GlobalNames.lock(resource, requester1, Scheduler.current().pid);
        assert.isFalse(GlobalNames.isLockable(resource, requester2));

        return next;
      }, []);
    }

    function assertFree() {
      assert.isTrue(GlobalNames.isLockable(resource, requester2));
      assert.strictEqual(GlobalNames.locks.size, 0);
    }

    it("frees the lock of a process that is done", () => {
      const process = spawnLocking(pauser);
      Scheduler.run();

      assert.isFalse(GlobalNames.isLockable(resource, requester2));

      Scheduler.resume(process);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assertFree();
    });

    it("frees the lock of a process that failed", () => {
      const error = new Error("my error");
      const process = spawnLocking(buildThrower(error));
      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(process.error, error);
      assertFree();
    });

    it("frees the lock of a process that was killed", () => {
      const process = spawnLocking(pauser);
      Scheduler.run();

      assert.isFalse(GlobalNames.isLockable(resource, requester2));

      Scheduler.exitSignal(ERTS.INIT_PID, process, Type.atom("kill"), "exit");

      assert.strictEqual(process.status, "exited");
      assertFree();
    });
  });

  describe("ETS tables of ended processes", () => {
    const data = Type.atom("my_data");
    const tableName = Type.atom("my_table");

    function createTable(options = {}) {
      return EtsTables.create({
        hasDecentralizedCounters: false,
        hasReadConcurrency: false,
        heir: null,
        isCompressed: false,
        isNamed: false,
        keypos: 1,
        name: tableName,
        protection: "protected",
        type: "set",
        writeConcurrency: false,
        ...options,
      });
    }

    // Spawns a process that makes a table with the given options and ends once it's resumed, runs it
    // until it waits, and returns {process, table}.
    function spawnOwner(options) {
      let table;

      const process = Scheduler.spawn(() => {
        table = createTable(options);
        return Scheduler.pause(identity);
      }, []);

      Scheduler.run();

      return {process, table};
    }

    function spawnWaiting() {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();

      return process;
    }

    function end(process) {
      Scheduler.resume(process);
      Scheduler.run();
      assert.strictEqual(process.status, "done");
    }

    // What EtsTables.find() gives when the waiting process calls it. The process ends.
    function findInProcess(process, id, operation) {
      let result;

      process.next = () => {
        result = EtsTables.find(id, operation);
        return identity;
      };

      end(process);

      return result;
    }

    function transferMessage(id, pid) {
      return Type.tuple([Type.atom("ETS-TRANSFER"), id, pid, data]);
    }

    it("deletes all tables of a process that is done, and frees the name", () => {
      let unnamedTable;

      const process = Scheduler.spawn(() => {
        unnamedTable = createTable();
        createTable({isNamed: true});
        return identity;
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(EtsTables.find(unnamedTable.id, "read"), "id");
      assert.strictEqual(EtsTables.find(tableName, "read"), "id");
      assert.strictEqual(EtsTables.owned.size, 0);
      assert.isNotNull(createTable({isNamed: true}));
    });

    it("deletes the tables of a process that failed", () => {
      const process = Scheduler.spawn(() => {
        createTable({isNamed: true});
        throw new Error("my error");
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "failed");
      assert.strictEqual(EtsTables.find(tableName, "read"), "id");
      assert.strictEqual(EtsTables.owned.size, 0);
    });

    it("keeps the tables of other processes", () => {
      const rootTable = createTable();
      const {process: otherProcess, table: otherTable} = spawnOwner();
      const {process} = spawnOwner();

      end(process);

      assert.strictEqual(EtsTables.find(rootTable.id, "write"), rootTable);
      assert.strictEqual(EtsTables.find(otherTable.id, "read"), otherTable);

      assert.deepStrictEqual(
        [...EtsTables.owned.keys()],
        [ERTS.INIT_PID, otherProcess.pid],
      );
    });

    it("gives a table to its live heir, with a message when the heir setting has data", () => {
      const heirProcess = spawnWaiting();
      const heir = {pid: heirProcess.pid, data};
      const {process, table} = spawnOwner({heir});

      end(process);

      assert.strictEqual(table.owner, heirProcess.pid);
      assert.deepStrictEqual(table.heir, heir);

      assert.deepStrictEqual(
        [...EtsTables.owned],
        [[heirProcess.pid, new Set([table])]],
      );

      assert.deepStrictEqual(heirProcess.mailbox.toArray(), [
        transferMessage(table.id, process.pid),
      ]);

      assert.strictEqual(findInProcess(heirProcess, table.id, "write"), table);
    });

    it("gives a table to its live heir without a message when the heir setting has no data", () => {
      const heirProcess = spawnWaiting();

      const {process, table} = spawnOwner({
        heir: {pid: heirProcess.pid, data: null},
      });

      end(process);

      assert.deepStrictEqual(heirProcess.mailbox.toArray(), []);
      assert.strictEqual(findInProcess(heirProcess, table.id, "write"), table);
    });

    it("adds the table to the ones the heir already has", () => {
      const {process: heirProcess, table: heirTable} = spawnOwner();

      const {process, table} = spawnOwner({
        heir: {pid: heirProcess.pid, data: null},
      });

      end(process);

      assert.deepStrictEqual(
        [...EtsTables.owned],
        [[heirProcess.pid, new Set([heirTable, table])]],
      );
    });

    it("gives the table of a process that failed to its live heir", () => {
      let table;

      Scheduler.spawn(() => {
        table = createTable({heir: {pid: ERTS.INIT_PID, data}});
        throw new Error("my error");
      }, []);

      Scheduler.run();

      assert.strictEqual(EtsTables.find(table.id, "write"), table);
      assert.lengthOf(Scheduler.current().mailbox.toArray(), 1);
    });

    it("the heir has access to the table when the stored PID is a copy", () => {
      const heirProcess = spawnWaiting();
      const pidCopy = clientPid(heirProcess.id);
      assert.notStrictEqual(pidCopy, heirProcess.pid);

      const {process, table} = spawnOwner({heir: {pid: pidCopy, data: null}});

      end(process);

      assert.strictEqual(table.owner, heirProcess.pid);
      assert.strictEqual(findInProcess(heirProcess, table.id, "write"), table);
    });

    it("the message wakes an heir that waits for one, and has the name of a named table", () => {
      const heirProcess = Scheduler.spawn(
        receiver(() => true),
        [],
      );

      const {process} = spawnOwner({
        heir: {pid: heirProcess.pid, data},
        isNamed: true,
      });

      end(process);

      assert.strictEqual(heirProcess.status, "done");

      assert.deepStrictEqual(
        heirProcess.result,
        transferMessage(tableName, process.pid),
      );
    });

    it("the message has the current name of a renamed table", () => {
      const heirProcess = spawnWaiting();
      const newName = Type.atom("new_name");

      const {process, table} = spawnOwner({
        heir: {pid: heirProcess.pid, data},
        isNamed: true,
      });

      EtsTables.rename(table, newName);
      end(process);

      assert.deepStrictEqual(heirProcess.mailbox.toArray(), [
        transferMessage(newName, process.pid),
      ]);
    });

    it("deletes a table whose heir ended", () => {
      const heirProcess = spawnWaiting();

      const {process, table} = spawnOwner({
        heir: {pid: heirProcess.pid, data},
      });

      end(heirProcess);
      end(process);

      assert.strictEqual(EtsTables.find(table.id, "read"), "id");
      assert.strictEqual(EtsTables.owned.size, 0);
    });

    it("deletes an inherited table when the heir ends", () => {
      const heirProcess = spawnWaiting();

      const {process, table} = spawnOwner({
        heir: {pid: heirProcess.pid, data: null},
      });

      end(process);
      end(heirProcess);

      assert.strictEqual(EtsTables.find(table.id, "read"), "id");
      assert.strictEqual(EtsTables.owned.size, 0);
    });

    it("drops the fixations of a process that ended, also of its own table that went to the heir", () => {
      const rootTable = createTable();
      let ownTable;

      const time = {
        monotonic: Type.integer(1),
        timestamp: Type.tuple([
          Type.integer(0),
          Type.integer(0),
          Type.integer(1),
        ]),
      };

      Scheduler.spawn(() => {
        ownTable = createTable({heir: {pid: ERTS.INIT_PID, data: null}});
        EtsTables.fix(rootTable, time);
        EtsTables.fix(ownTable, time);
        EtsTables.fix(createTable(), time);

        return identity;
      }, []);

      EtsTables.fix(rootTable, time);
      Scheduler.run();

      assert.strictEqual(ownTable.owner, ERTS.INIT_PID);
      assert.strictEqual(ownTable.fixations.size, 0);
      assert.deepStrictEqual([...rootTable.fixations], [[ERTS.INIT_PID, 1]]);
      assert.deepStrictEqual(
        [...EtsTables.fixed],
        [[ERTS.INIT_PID, new Set([rootTable])]],
      );
    });

    it("deletes the table of a process that is its own heir", () => {
      let table;

      Scheduler.spawn(() => {
        table = createTable({heir: {pid: Scheduler.current().pid, data}});
        return identity;
      }, []);

      Scheduler.run();

      assert.isNotNull(table.heir);
      assert.strictEqual(EtsTables.find(table.id, "read"), "id");
      assert.strictEqual(EtsTables.owned.size, 0);
    });

    describe("ended by an exit signal", () => {
      const dictionaryKey = Type.atom("my_key");
      const reason = Type.atom("my_reason");

      // Makes a table and puts a dictionary entry in the running process.
      function setUpOwner() {
        ProcessDictionary.put(dictionaryKey, data);
        return createTable({isNamed: true});
      }

      function assertCleanedUp(process, table) {
        assert.strictEqual(process.status, "exited");
        assert.deepStrictEqual(process.exitReason, reason);
        assert.isNull(process.dictionary);
        assert.strictEqual(EtsTables.find(table.id, "read"), "id");
        assert.strictEqual(EtsTables.owned.size, 0);
      }

      // Spawns a process that makes a table and puts a dictionary entry, then waits for a message
      // that never comes. Returns {process, table}.
      function spawnWaitingOwner() {
        let table;

        const process = Scheduler.spawn(() => {
          table = setUpOwner();
          return Scheduler.waitForMessage(identity);
        }, []);

        Scheduler.run();

        assert.strictEqual(process.status, "waiting");
        assert.isNotNull(process.dictionary);

        return {process, table};
      }

      it("cleans up a waiting process ended by a signal from the root process", () => {
        const {process, table} = spawnWaitingOwner();

        Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

        assertCleanedUp(process, table);
      });

      it("cleans up a waiting process ended through a link by a process that failed", () => {
        const {process, table} = spawnWaitingOwner();

        const failing = Scheduler.spawn(() => {
          throw new HologramBoxedError(reason, Type.atom("exit"));
        }, []);

        Scheduler.link(process, failing);
        Scheduler.run();

        assert.strictEqual(failing.status, "failed");
        assertCleanedUp(process, table);
      });

      it("cleans up a process that ends itself with a signal it sent", () => {
        let table;

        const process = Scheduler.spawn(() => {
          table = setUpOwner();
          Scheduler.exitSignal(
            state.process.pid,
            state.process,
            reason,
            "exit",
          );

          return identity;
        }, []);

        Scheduler.run();

        assertCleanedUp(process, table);
      });

      it("cleans up a hibernating process ended by a signal", () => {
        let table;

        const process = Scheduler.spawn(() => {
          table = setUpOwner();

          x[0] = Type.atom("my_module");
          x[1] = Type.atom("my_fun");
          x[2] = Type.list();

          return Scheduler.hibernate;
        }, []);

        Scheduler.run();
        assert.strictEqual(process.status, "waiting");

        Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

        assertCleanedUp(process, table);
      });

      it("gives the table to a live heir with ETS-TRANSFER before the EXIT and DOWN messages", () => {
        const heirProcess = spawnWaiting();
        heirProcess.trapExit = true;

        const {process, table} = spawnOwner({
          heir: {pid: heirProcess.pid, data},
        });

        const ref = ERTS.uniqueReference();
        Scheduler.link(heirProcess, process);
        Scheduler.monitor(
          heirProcess,
          process,
          ref,
          Type.atom("process"),
          process.pid,
        );

        Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

        assert.strictEqual(table.owner, heirProcess.pid);

        assert.deepStrictEqual(heirProcess.mailbox.toArray(), [
          transferMessage(table.id, process.pid),
          Type.tuple([Type.atom("EXIT"), process.pid, reason]),
          Type.tuple([
            Type.atom("DOWN"),
            ref,
            Type.atom("process"),
            process.pid,
            reason,
          ]),
        ]);
      });

      it("drops the message for an heir that an earlier signal ended", () => {
        const heirProcess = spawnWaiting();

        const {process, table} = spawnOwner({
          heir: {pid: heirProcess.pid, data},
        });

        // Its end sends a signal to the owner first, and the message goes behind the one to the heir.
        const linked = spawnWaiting();
        Scheduler.link(linked, process);
        Scheduler.link(linked, heirProcess);

        Scheduler.exitSignal(ERTS.INIT_PID, linked, reason, "exit");

        assert.deepStrictEqual(heirProcess.exitReason, reason);
        assertCleanedUp(process, table);
      });
    });
  });

  describe("process dictionaries", () => {
    const key = Type.atom("my_key");
    const outsideValue = Type.integer(1);
    const insideValue = Type.integer(2);

    it("gives a spawned process its own empty dictionary", () => {
      ProcessDictionary.put(key, outsideValue);

      let seen = null;

      function inspector() {
        seen = ProcessDictionary.entries();
        return state.stack.pop();
      }

      Scheduler.spawn(inspector, []);
      Scheduler.run();

      assert.deepStrictEqual(seen, []);
      assert.deepStrictEqual(ProcessDictionary.entries(), [
        [key, outsideValue],
      ]);
    });

    it("keeps a paused process's dictionary until it resumes, hidden from other processes", () => {
      let seenOnResume = null;

      function afterPause() {
        seenOnResume = ProcessDictionary.entries();
        return state.stack.pop();
      }

      function putThenPause() {
        ProcessDictionary.put(key, insideValue);
        return Scheduler.pause(afterPause);
      }

      const pausing = Scheduler.spawn(putThenPause, []);
      Scheduler.run();

      assert.deepStrictEqual(
        pausing.dictionary,
        Type.map([[key, insideValue]]),
      );

      assert.deepStrictEqual(ProcessDictionary.entries(), []);

      let seenInBetween = null;

      function inspector() {
        seenInBetween = ProcessDictionary.entries();
        return state.stack.pop();
      }

      Scheduler.spawn(inspector, []);
      Scheduler.resume(pausing);
      Scheduler.run();

      assert.deepStrictEqual(seenInBetween, []);
      assert.deepStrictEqual(seenOnResume, [[key, insideValue]]);
      assert.strictEqual(pausing.status, "done");
      assert.deepStrictEqual(ProcessDictionary.entries(), []);
    });

    it("holds no dictionary in a process while it runs", () => {
      let seen;

      function afterPause() {
        seen = Scheduler.current().dictionary;
        return state.stack.pop();
      }

      function putThenPause() {
        ProcessDictionary.put(key, insideValue);
        return Scheduler.pause(afterPause);
      }

      const process = Scheduler.spawn(putThenPause, []);
      Scheduler.run();
      Scheduler.resume(process);
      Scheduler.run();

      assert.isNull(seen);
    });

    it("holds the root's dictionary and call stack in the root process only while another process runs", () => {
      const frame = {module: "my_module", function: "my_fun"};
      CallStack.reset();
      CallStack.push(frame);
      ProcessDictionary.put(key, outsideValue);

      const root = Scheduler.current();
      const seen = [];

      function inspector() {
        ProcessDictionary.put(key, insideValue);
        seen.push([root.dictionary, root.frames]);
        return state.stack.pop();
      }

      Scheduler.spawn(inspector, []);
      Scheduler.spawn(inspector, []);
      Scheduler.run();

      const dictionary = Type.map([[key, outsideValue]]);

      assert.deepStrictEqual(seen, [
        [dictionary, [frame]],
        [dictionary, [frame]],
      ]);

      assert.isNull(root.dictionary);
      assert.isNull(root.frames);
      assert.deepStrictEqual(CallStack.frames(), [frame]);

      CallStack.reset();
    });

    // The root's dictionary is null when it's empty.
    for (const [description, outsideEntries] of [
      ["filled", [[key, outsideValue]]],
      ["empty", []],
    ]) {
      it(`leaves the root's ${description} dictionary as it was after the loop`, () => {
        for (const [entryKey, value] of outsideEntries) {
          ProcessDictionary.put(entryKey, value);
        }

        function putThenReturn() {
          ProcessDictionary.put(key, insideValue);
          return state.stack.pop();
        }

        Scheduler.spawn(putThenReturn, []);
        Scheduler.run();

        assert.deepStrictEqual(ProcessDictionary.entries(), outsideEntries);
      });

      it(`leaves the root's ${description} dictionary as it was when a process fails`, () => {
        for (const [entryKey, value] of outsideEntries) {
          ProcessDictionary.put(entryKey, value);
        }

        function putThenThrow() {
          ProcessDictionary.put(key, insideValue);
          throw new Error("boom");
        }

        const process = Scheduler.spawn(putThenThrow, []);
        Scheduler.run();

        assert.strictEqual(process.status, "failed");
        assert.deepStrictEqual(ProcessDictionary.entries(), outsideEntries);
      });

      it(`puts the root's ${description} dictionary back when the loop throws with a process switched in`, () => {
        for (const [entryKey, value] of outsideEntries) {
          ProcessDictionary.put(entryKey, value);
        }

        const process = Scheduler.spawn(identity, []);
        process.dictionary = Type.map([[key, insideValue]]);

        breakSwitch(process);

        assert.throws(() => Scheduler.run(), "boom");
        assert.deepStrictEqual(ProcessDictionary.entries(), outsideEntries);
        assert.isNull(Scheduler.current().dictionary);
        assert.isNull(Scheduler.current().frames);
      });
    }

    it("drops the dictionary of a process that ended", () => {
      function putThenReturn() {
        ProcessDictionary.put(key, insideValue);
        return state.stack.pop();
      }

      function putThenThrow() {
        ProcessDictionary.put(key, insideValue);
        throw new Error("boom");
      }

      const done = Scheduler.spawn(putThenReturn, []);
      const failed = Scheduler.spawn(putThenThrow, []);
      Scheduler.run();

      assert.isNull(done.dictionary);
      assert.isNull(failed.dictionary);
    });
  });

  describe("drains", () => {
    it("runs a spawned process on a microtask", async () => {
      const process = Scheduler.spawn(identity, [123]);

      assert.strictEqual(process.status, "runnable");

      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, 123);
    });

    it("runs a resumed process on a microtask", async () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.run();
      Scheduler.resume(process, [123]);

      assert.strictEqual(process.status, "runnable");

      await nextMacrotask();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, 123);
    });

    it("schedules one drain for spawns in the same tick", async () => {
      const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");

      const process1 = Scheduler.spawn(identity, [1]);
      const process2 = Scheduler.spawn(identity, [2]);

      assert.strictEqual(queueMicrotaskSpy.callCount, 1);

      await nextMacrotask();

      assert.strictEqual(process1.status, "done");
      assert.strictEqual(process2.status, "done");
    });

    it("only queues processes spawned or resumed inside a running loop", async () => {
      const log = [];

      function logArg() {
        log.push(x[0]);
        return state.stack.pop();
      }

      const waiting = Scheduler.spawn(pauser, []);
      Scheduler.run();

      function spawnerResumer() {
        Scheduler.spawn(logArg, ["spawned"]);
        Scheduler.resume(waiting, ["resumed"]);
        return state.stack.pop();
      }

      Scheduler.spawn(spawnerResumer, []);

      const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");

      Scheduler.run();

      assert.strictEqual(queueMicrotaskSpy.callCount, 0);
      assert.deepStrictEqual(log, ["spawned"]);
      assert.strictEqual(waiting.status, "done");
      assert.strictEqual(waiting.result, "resumed");

      await nextMacrotask();

      assert.deepStrictEqual(log, ["spawned"]);
    });

    it("runs the processes still queued on a microtask when the loop throws", async () => {
      const broken = Scheduler.spawn(identity, []);
      const queued = Scheduler.spawn(identity, [123]);

      breakSwitch(broken);

      assert.throws(() => Scheduler.run(), "boom");
      assert.strictEqual(queued.status, "runnable");

      await nextMacrotask();

      assert.strictEqual(queued.status, "done");
    });
  });

  describe("limit per turn of the event loop", () => {
    let log, now;

    // Takes the given number of milliseconds, and logs the name.
    const worker = () => {
      const [name, duration] = x;
      log.push(name);
      now += duration;

      return state.stack.pop();
    };

    // Waits for promises that are settled already, one after another, and takes a little time before
    // each. Gives up in the end, so that a test fails instead of hanging.
    const awaiter = () => {
      let waitCount = 0;

      const loop = (stack) => {
        ++waitCount;
        now += 0.01;

        return waitCount === 20_000
          ? stack.pop()
          : Scheduler.awaitPromise(Promise.resolve(1), loop);
      };

      return loop;
    };

    // Waits until a message of another thread has ended the processes.
    const assertKilledByEnvelope = async (processes) => {
      const {port1, port2} = new MessageChannel();
      const originalHandlers = Threads.handlers;

      Threads.handlers = {
        kill: () =>
          processes
            .filter((process) => process.exitReason === null)
            .forEach((process) =>
              Scheduler.exitSignal(
                ERTS.INIT_PID,
                process,
                Type.atom("kill"),
                "exit",
              ),
            ),
      };

      try {
        Threads.connect(0, 1, port1);

        port2.postMessage({
          body: {type: "kill"},
          clock: 0,
          knows: {entries: [], spawns: []},
          now: 0,
        });

        await waitUntil(() =>
          processes.every((process) => process.exitReason !== null),
        );
      } finally {
        Threads.handlers = originalHandlers;
        port2.close();
      }

      processes.forEach((process) =>
        assert.deepStrictEqual(process.exitReason, Type.atom("killed")),
      );
    };

    // Lets the microtask that the first spawn scheduled run the loop.
    const runLoop = () => Promise.resolve();

    // Passes the limit, with another process queued behind the one that does.
    const passLimit = async () => {
      Scheduler.spawn(worker, ["long", 5]);
      const queued = Scheduler.spawn(worker, ["queued", 0]);

      await runLoop();

      assert.deepStrictEqual(log, ["long"]);
      assert.strictEqual(queued.status, "runnable");

      return queued;
    };

    const waitUntil = async (condition) => {
      while (!condition()) {
        await waitForEventLoop();
      }
    };

    beforeEach(() => {
      log = [];
      now = 1_000;
      ERTS.threads = Threads;
      sinon.stub(performance, "now").callsFake(() => now);
    });

    afterEach(() => {
      Scheduler.reset();
      Threads.reset();
      ERTS.threads = null;
    });

    it("stops the loop, which goes on in the next turn", async () => {
      const logsAtPosts = [];
      const postMessage = MessagePort.prototype.postMessage;

      sinon
        .stub(MessagePort.prototype, "postMessage")
        .callsFake(function (message) {
          logsAtPosts.push([...log]);
          postMessage.call(this, message);
        });

      ["a", "b", "c", "d", "e"].forEach((name) =>
        Scheduler.spawn(worker, [name, 3]),
      );

      await runLoop();

      assert.deepStrictEqual(log, ["a", "b"]);
      assert.isFalse(Scheduler.isBusy());
      assert.strictEqual(Scheduler.current().id, 0);

      await waitUntil(() => log.length > 4);

      assert.deepStrictEqual(log, ["a", "b", "c", "d", "e"]);

      // Each turn posts its message before it runs anything.
      assert.deepStrictEqual(logsAtPosts, [
        [],
        ["a", "b"],
        ["a", "b", "c", "d"],
      ]);
    });

    it("counts over all the runs of a turn", async () => {
      const postMessageSpy = sinon.spy(MessagePort.prototype, "postMessage");

      Scheduler.spawn(worker, ["a", 3]);
      await runLoop();

      Scheduler.spawn(worker, ["b", 3]);
      Scheduler.spawn(worker, ["c", 3]);
      await runLoop();

      assert.deepStrictEqual(log, ["a", "b"]);
      sinon.assert.calledOnce(postMessageSpy);

      await waitUntil(() => log.length > 2);

      assert.deepStrictEqual(log, ["a", "b", "c"]);
      sinon.assert.calledTwice(postMessageSpy);
    });

    it("counts the time between the runs of a turn", async () => {
      Scheduler.spawn(worker, ["a", 0]);
      await runLoop();

      now += 5;
      const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");
      Scheduler.spawn(worker, ["b", 0]);

      sinon.assert.notCalled(queueMicrotaskSpy);

      await waitUntil(() => log.length > 1);

      assert.deepStrictEqual(log, ["a", "b"]);
    });

    it("starts anew for a run after a pause, which starts at once", async () => {
      const waiting = Scheduler.spawn(pauser, []);
      Scheduler.spawn(worker, ["a", 5]);
      await runLoop();

      assert.strictEqual(waiting.status, "waiting");

      // Long enough for the message that ends the turn to arrive.
      await new Promise((resolve) => setTimeout(resolve, 20));

      now += 1_000;
      Scheduler.resume(waiting, [123]);
      ["b", "c", "d"].forEach((name) => Scheduler.spawn(worker, [name, 3]));

      await runLoop();

      assert.strictEqual(waiting.result, 123);
      assert.deepStrictEqual(log, ["a", "b", "c"]);
    });

    it("posts nothing while no process runs", async () => {
      Scheduler.spawn(worker, ["a", 10]);
      await runLoop();

      const postMessageSpy = sinon.spy(MessagePort.prototype, "postMessage");

      await new Promise((resolve) => setTimeout(resolve, 20));

      sinon.assert.notCalled(postMessageSpy);
    });

    it("doesn't exist without the worker pool", () => {
      const channelSpy = sinon.spy(globalThis, "MessageChannel");
      ERTS.threads = null;

      Scheduler.spawn(worker, ["a", 10]);
      Scheduler.spawn(worker, ["b", 10]);
      Scheduler.spawn(worker, ["c", 10]);

      Scheduler.run();

      assert.deepStrictEqual(log, ["a", "b", "c"]);
      sinon.assert.notCalled(channelSpy);
    });

    it("lets a message of another thread end processes that keep each other busy", async () => {
      let turnCount = 0;

      // Gives up in the end, so that the test fails instead of hanging.
      const busy = () => {
        ++turnCount;
        now += 0.01;

        if (turnCount >= 20_000) {
          throw new Error("never ended");
        }

        state.stack.push(busy);
        return Scheduler.yield;
      };

      await assertKilledByEnvelope([
        Scheduler.spawn(busy, []),
        Scheduler.spawn(busy, []),
      ]);
    });

    it("lets a message of another thread end a process that awaits settled promises", async () => {
      await assertKilledByEnvelope([Scheduler.spawn(awaiter(), [])]);
    });

    it("lets a message of another thread end several processes that await settled promises", async () => {
      await assertKilledByEnvelope([
        Scheduler.spawn(awaiter(), []),
        Scheduler.spawn(awaiter(), []),
        Scheduler.spawn(awaiter(), []),
      ]);
    });

    it("holds for a process spawned once it has passed", async () => {
      await passLimit();
      const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");

      Scheduler.spawn(worker, ["spawned", 0]);

      sinon.assert.notCalled(queueMicrotaskSpy);

      await waitUntil(() => log.length > 1);

      assert.deepStrictEqual(log, ["long", "queued", "spawned"]);
    });

    it("doesn't hold for start(), which runs only its own process", async () => {
      await passLimit();
      const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");

      const result = Scheduler.start(pausable(identity), [123]);

      assert.strictEqual(result, 123);
      assert.deepStrictEqual(log, ["long"]);
      sinon.assert.notCalled(queueMicrotaskSpy);

      await waitUntil(() => log.length > 1);

      assert.deepStrictEqual(log, ["long", "queued"]);
    });

    it("doesn't hold for callEntry(), but for what its call spawns", async () => {
      await passLimit();
      const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");

      const spawner = () => {
        Scheduler.spawn(worker, ["spawned", 0]);
        x[0] = 123;
        return state.stack.pop();
      };

      assert.strictEqual(Scheduler.callEntry(spawner, []), 123);
      assert.deepStrictEqual(log, ["long"]);
      sinon.assert.notCalled(queueMicrotaskSpy);

      await waitUntil(() => log.length > 1);

      assert.deepStrictEqual(log, ["long", "queued", "spawned"]);
    });

    it("stops a direct run() after one process once it has passed", async () => {
      const postMessageSpy = sinon.spy(MessagePort.prototype, "postMessage");

      ["a", "b", "c", "d"].forEach((name) =>
        Scheduler.spawn(worker, [name, 5]),
      );

      await runLoop();
      Scheduler.run();

      assert.deepStrictEqual(log, ["a", "b"]);
      sinon.assert.calledOnce(postMessageSpy);

      await waitUntil(() => log.length > 3);

      assert.deepStrictEqual(log, ["a", "b", "c", "d"]);
      sinon.assert.calledThrice(postMessageSpy);
    });

    it("starts anew after reset(), which drops the message on its way", async () => {
      const dropped = await passLimit();

      Scheduler.reset();

      // Long enough for the dropped message to arrive.
      await new Promise((resolve) => setTimeout(resolve, 20));

      assert.strictEqual(dropped.status, "runnable");

      log = [];
      const queued = await passLimit();

      await waitUntil(() => log.length > 1);

      assert.deepStrictEqual(log, ["long", "queued"]);
      assert.strictEqual(queued.status, "done");
    });

    it("starts anew for a process spawned right after reset()", async () => {
      await passLimit();

      Scheduler.reset();
      log = [];
      ["a", "b", "c"].forEach((name) => Scheduler.spawn(worker, [name, 3]));

      await runLoop();

      assert.deepStrictEqual(log, ["a", "b"]);

      await waitUntil(() => log.length > 2);

      assert.deepStrictEqual(log, ["a", "b", "c"]);
    });
  });

  describe("callEntry()", () => {
    let error;

    beforeEach(() => {
      globalThis.Hologram.config.stacktraces = true;

      error = new HologramBoxedError(
        Type.atom("my_reason"),
        Type.atom("throw"),
      );
    });

    afterEach(() => {
      globalThis.Hologram.config.stacktraces = false;
    });

    // Returns x0 * 10 + x1.
    function combine() {
      x[0] = x[0] * 10 + x[1];
      return state.stack.pop();
    }

    function frameNames() {
      return CallStack.snapshot().map((frame) => frame.function);
    }

    // Runs the JS function in a block of a spawned process, with a saved value on the stack and one
    // frame on the call stack. Returns what the function returned.
    function runInProcess(fun) {
      let result;

      function body(stack) {
        stack.push("saved");
        result = fun();

        assert.strictEqual(stack.pop(), "saved");

        return stack.pop();
      }

      const process = Scheduler.spawn(
        Scheduler.tracedEntry(buildFrame("caller"), body),
        [],
      );

      Scheduler.run();

      assert.isNull(process.error);
      assert.strictEqual(process.status, "done");

      return result;
    }

    describe("outside the loop", () => {
      it("passes the args and returns the result", () => {
        assert.strictEqual(Scheduler.callEntry(combine, [4, 7]), 47);
      });

      it("gives undefined for a missing arg, not what other code left in the registers", () => {
        x[1] = "stale";

        const entry = (stack) => {
          x[0] = [x[0], x[1]];
          return stack.pop();
        };

        assert.deepStrictEqual(Scheduler.callEntry(entry, ["a"]), [
          "a",
          undefined,
        ]);
      });

      it("runs a function that calls another one", () => {
        function continuation() {
          x[0] = [state.stack.pop(), x[0]];
          return state.stack.pop();
        }

        const caller = buildCaller(combine, continuation, ["saved"]);

        assert.deepStrictEqual(Scheduler.callEntry(caller, [4, 7]), [
          "saved",
          47,
        ]);
      });

      it("runs a function that returns a label", () => {
        function body(stack, label) {
          if (label === undefined) {
            stack.push(body);
            return 3;
          }

          x[0] = label;
          return stack.pop();
        }

        assert.strictEqual(Scheduler.callEntry(body, []), 3);
      });

      it("runs deep body recursion without growing the JS stack", () => {
        // sum(n) = n + sum(n - 1), sum(0) = 0
        function sum() {
          const n = x[0];

          if (n === 0) {
            return state.stack.pop();
          }

          state.stack.push(n, sumContinuation);
          x[0] = n - 1;
          return sum;
        }

        function sumContinuation() {
          x[0] = state.stack.pop() + x[0];
          return state.stack.pop();
        }

        assert.strictEqual(Scheduler.callEntry(sum, [100_000]), 5_000_050_000);
      });

      it("runs as the root process, on its stack", () => {
        const root = Scheduler.current();

        const seen = Scheduler.callEntry((stack) => {
          x[0] = {
            current: Scheduler.current(),
            process: state.process,
            stack,
            stateStack: state.stack,
          };

          return stack.pop();
        }, []);

        assert.strictEqual(seen.current, root);
        assert.isNull(seen.process);
        assert.strictEqual(seen.stack, root.stack);
        assert.strictEqual(seen.stateStack, root.stack);
      });

      it("leaves the stack, the registers and the state empty", () => {
        Scheduler.callEntry(combine, [4, 7]);

        assert.deepStrictEqual(Scheduler.current().stack, []);
        assert.isNull(state.process);
        assert.isNull(state.stack);
        assert.strictEqual(state.x, x);
        assert.strictEqual(x.length, 0);
      });

      it("leaves the stack, the registers and the state empty when the function throws", () => {
        const entry = buildCaller(buildThrower(error), identity, [1]);

        assert.throws(() => Scheduler.callEntry(entry, [4, 7]));

        assert.deepStrictEqual(Scheduler.current().stack, []);
        assert.isNull(state.process);
        assert.isNull(state.stack);
        assert.strictEqual(x.length, 0);
      });

      it("receives a message that is in the mailbox", () => {
        const message = Type.integer(123);
        Scheduler.send(ERTS.INIT_PID, message);

        const result = Scheduler.callEntry(
          receiver(() => true),
          [],
        );

        assert.strictEqual(result, message);
        assert.deepStrictEqual(Scheduler.current().mailbox.toArray(), []);
      });

      it("runs a process spawned during the call on a microtask after it", async () => {
        const spawned = Scheduler.callEntry(() => {
          const process = Scheduler.spawn(identity, [123]);
          Scheduler.run();
          x[0] = process;
          return state.stack.pop();
        }, []);

        assert.strictEqual(spawned.status, "runnable");

        await nextMacrotask();

        assert.strictEqual(spawned.status, "done");
        assert.strictEqual(spawned.result, 123);
      });

      it("lets run() run the queued processes after the call, also when the function throws", () => {
        const process = Scheduler.spawn(identity, [123]);

        assert.throws(() => Scheduler.callEntry(buildThrower(error), []));
        Scheduler.run();

        assert.strictEqual(process.status, "done");
      });
    });

    describe("inside a running block", () => {
      it("returns the result, and the block goes on with its saved values", () => {
        function body(stack) {
          const saved = x[0];
          stack.push(saved);
          const result = Scheduler.callEntry(combine, [4, 7]);
          x[0] = [stack.pop(), saved, result];
          return stack.pop();
        }

        const process = Scheduler.spawn(body, ["mine"]);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.result, ["mine", "mine", 47]);
      });

      it("runs as the process, with its stack, dictionary and mailbox", () => {
        const key = Type.atom("my_key");
        const value = Type.integer(1);
        const message = Type.integer(2);
        let seen = null;

        function callee(stack) {
          seen = {
            current: Scheduler.current(),
            process: state.process,
            stack,
            stored: ProcessDictionary.get(key),
          };

          return receiver(() => true);
        }

        function body(stack) {
          ProcessDictionary.put(key, value);
          x[0] = Scheduler.callEntry(callee, []);
          assert.strictEqual(state.process, process);
          assert.strictEqual(state.stack, stack);
          return stack.pop();
        }

        const process = Scheduler.spawn(body, []);
        const stack = process.stack;
        Scheduler.send(process.pid, message);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.strictEqual(process.result, message);
        assert.strictEqual(seen.current, process);
        assert.strictEqual(seen.process, process);
        assert.strictEqual(seen.stack, stack);
        assert.strictEqual(seen.stored, value);
      });

      it("only queues a process spawned during the call", () => {
        const spawned = runInProcess(() =>
          Scheduler.callEntry(() => {
            const process = Scheduler.spawn(identity, [123]);
            Scheduler.run();
            assert.strictEqual(process.status, "runnable");
            x[0] = process;
            return state.stack.pop();
          }, []),
        );

        assert.strictEqual(spawned.status, "done");
      });
    });

    it("works inside another call in a running block", () => {
      const seen = runInProcess(() => {
        const process = state.process;

        return Scheduler.callEntry(
          (stack) => {
            stack.push(x[0]);
            const result = Scheduler.callEntry(combine, [4, 7]);

            x[0] = [
              stack.pop(),
              result,
              state.process === process,
              state.stack === stack,
            ];

            return stack.pop();
          },
          ["mine"],
        );
      });

      assert.deepStrictEqual(seen, ["mine", 47, true, true]);
    });

    it("works inside another call outside the loop", () => {
      function outer(stack) {
        const saved = x[0];
        stack.push(saved);
        const result = Scheduler.callEntry(combine, [4, 7]);

        // The outer call still runs, so this does nothing.
        Scheduler.run();

        x[0] = [stack.pop(), result, spawned.status, state.stack === stack];
        return stack.pop();
      }

      const spawned = Scheduler.spawn(identity, []);

      assert.deepStrictEqual(Scheduler.callEntry(outer, ["mine"]), [
        "mine",
        47,
        "runnable",
        true,
      ]);
    });

    describe("code that would have to wait", () => {
      const message = Type.atom("my_message");
      const timedOut = Type.atom("timed_out");

      const callers = [
        ["the root process", (fun) => fun()],
        ["a spawned process", runInProcess],
      ];

      let clock;

      beforeEach(() => {
        clock = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout", "performance"],
        });
      });

      afterEach(() => {
        Scheduler.reset();
        clock.restore();
      });

      // Returns a block that looks at every message in the mailbox, takes none, and then waits.
      function refusingReceiver(timeout) {
        function loop() {
          if (Scheduler.peekMessage() === undefined) {
            return Scheduler.waitForMessage(loop, timeout, timeoutBlock);
          }

          Scheduler.nextMessage();
          return loop;
        }

        return loop;
      }

      function timeoutBlock(stack) {
        Scheduler.resetReceive();
        x[0] = timedOut;
        return stack.pop();
      }

      for (const [name, runIn] of callers) {
        describe(`in ${name}`, () => {
          for (const timeout of [Infinity, 100]) {
            it(`throws for a receive with timeout ${timeout}, and ends the receive`, () => {
              runIn(() => {
                const process = Scheduler.current();
                const stackBefore = process.stack.slice();
                Scheduler.send(process.pid, message);

                assertCantWait(
                  () => Scheduler.callEntry(refusingReceiver(timeout), []),
                  "wait for a message",
                );

                assert.strictEqual(process.status, "running");
                assert.isNull(process.next);
                assert.isFalse(process.waitingForMessage);
                assert.isNull(process.receiveTimer);
                assert.isNull(process.timeoutNext);
                assert.strictEqual(clock.countTimers(), 0);
                assert.deepStrictEqual(process.stack, stackBefore);
                assert.strictEqual(Scheduler.peekMessage(), message);
              });
            });
          }

          it("runs the timeout block of a receive with timeout 0", () => {
            const result = runIn(() =>
              Scheduler.callEntry(refusingReceiver(0), []),
            );

            assert.strictEqual(result, timedOut);
          });

          it("throws for pause(), with the process unchanged", () => {
            runIn(() => {
              const process = Scheduler.current();

              assertCantWait(() => Scheduler.callEntry(pauser, []), "pause");

              assert.strictEqual(process.status, "running");
              assert.isNull(process.next);
            });
          });
        });
      }

      it("lets the code that made the call catch the error", () => {
        function body() {
          return Scheduler.callEntry(refusingReceiver(Infinity), []);
        }

        const process = Scheduler.spawn(buildCaller(body, buildCatcher()), []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assertCantWait(() => {
          throw process.result.caught;
        }, "wait for a message");
      });

      it("fails the process when nothing catches the error", () => {
        const process = Scheduler.spawn(
          () => Scheduler.callEntry(refusingReceiver(Infinity), []),
          [],
        );

        Scheduler.run();

        assert.strictEqual(process.status, "failed");
        assert.instanceOf(process.error, HologramBoxedError);
      });

      it("lets the process wait after the call", () => {
        function body() {
          assert.throws(() =>
            Scheduler.callEntry(refusingReceiver(Infinity), []),
          );

          return receiver(() => true);
        }

        const process = Scheduler.spawn(body, []);

        Scheduler.run();

        assert.strictEqual(process.status, "waiting");

        Scheduler.send(process.pid, message);
        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.strictEqual(process.result, message);
      });
    });

    describe("frames", () => {
      it("keeps the frames of the JS caller below the function's, and takes the function's away", () => {
        const seen = runInProcess(() => {
          const callee = Scheduler.tracedEntry(buildFrame("callee"), () => {
            x[0] = frameNames();
            return state.stack.pop();
          });

          return [Scheduler.callEntry(callee, []), frameNames()];
        });

        assert.deepStrictEqual(seen, [["callee", "caller"], ["caller"]]);
      });

      it("keeps the frame of the JS caller when the function makes a tail call", () => {
        const seen = runInProcess(() =>
          Scheduler.callEntry(() => {
            Scheduler.dropFrame();
            x[0] = frameNames();
            return state.stack.pop();
          }, []),
        );

        assert.deepStrictEqual(seen, ["caller"]);
      });
    });

    describe("errors", () => {
      // Calls a function with a frame and saved values that calls the given block. Returns the error
      // the call throws, with the stack and the call stack checked to be as before the call.
      function catchFromCall(block) {
        const entry = Scheduler.tracedEntry(
          buildFrame("outer"),
          buildCaller(
            Scheduler.tracedEntry(buildFrame("inner"), block),
            identity,
            [1, 2],
          ),
        );

        const stack = Scheduler.current().stack;
        const stackBefore = stack.slice();
        const namesBefore = frameNames();

        let thrown = null;

        try {
          Scheduler.callEntry(entry, []);
        } catch (caught) {
          thrown = caught;
        }

        assert.deepStrictEqual(stack, stackBefore);
        assert.deepStrictEqual(frameNames(), namesBefore);

        return thrown;
      }

      it("runs a continuation of the call that catches the error", () => {
        const seen = runInProcess(() => {
          const stackBefore = state.stack.slice();

          const thrower = Scheduler.tracedEntry(
            buildFrame("thrower"),
            buildThrower(error),
          );

          const entry = Scheduler.tracedEntry(
            buildFrame("handling"),
            buildCaller(thrower, buildCatcher()),
          );

          const result = Scheduler.callEntry(entry, []);

          assert.deepStrictEqual(state.stack, stackBefore);

          return [result.caught, frameNames()];
        });

        assert.deepStrictEqual(seen, [error, ["caller"]]);
      });

      it("lets a continuation of the outer call catch an error of a call inside it", () => {
        const inner = () => Scheduler.callEntry(buildThrower(error), []);
        const outer = buildCaller(inner, buildCatcher());

        assert.strictEqual(Scheduler.callEntry(outer, []).caught, error);
        assert.deepStrictEqual(Scheduler.current().stack, []);
      });

      it("throws an error nothing in the call catches to the JS caller", () => {
        const block = buildThrower(error);

        assert.strictEqual(catchFromCall(block), error);

        assert.strictEqual(
          runInProcess(() => catchFromCall(block)),
          error,
        );
      });

      it("throws a JS error to the JS caller, past the continuations that catch errors", () => {
        const jsError = new Error("my error");
        const catcher = sinon.spy();
        catcher.catches = true;
        const block = buildCaller(buildThrower(jsError), catcher);

        assert.strictEqual(catchFromCall(block), jsError);

        assert.strictEqual(
          runInProcess(() => catchFromCall(block)),
          jsError,
        );

        assert.isFalse(catcher.called);
      });

      it("throws when a block returns null or undefined without ending the call", () => {
        for (const value of [null, undefined]) {
          for (const thrown of [
            catchFromCall(() => value),
            runInProcess(() => catchFromCall(() => value)),
          ]) {
            assert.instanceOf(thrown, HologramInterpreterError);

            assert.strictEqual(
              thrown.message,
              `a block returned ${value} without ending the call`,
            );
          }
        }
      });

      describe("when the unwinding throws too", () => {
        const overflow = new RangeError("Maximum call stack size exceeded");

        const callers = [
          ["outside the loop", (fun) => fun()],
          ["in a running block", runInProcess],
        ];

        for (const [name, runIn] of callers) {
          it(`leaves both stacks as they were when popping a frame throws, ${name}`, () => {
            const thrown = runIn(() => {
              const popStub = sinon.stub(CallStack, "pop").throws(overflow);

              try {
                return catchFromCall(buildThrower(error));
              } finally {
                popStub.restore();
              }
            });

            assert.strictEqual(thrown, overflow);
          });

          it(`leaves both stacks as they were when looking for a continuation throws, ${name}`, () => {
            const continuation = () => null;

            Object.defineProperty(continuation, "catches", {
              get() {
                throw overflow;
              },
            });

            // buildCaller() would read catches itself.
            const block = (stack) => {
              stack.push(1, continuation);
              return buildThrower(error);
            };

            assert.strictEqual(
              runIn(() => catchFromCall(block)),
              overflow,
            );
          });
        }
      });

      it("doesn't run a continuation below the call when the JS caller handles the error", () => {
        function body(stack) {
          x[0] = catchFromCall(buildThrower(error));
          return stack.pop();
        }

        const process = Scheduler.spawn(buildCaller(body, buildCatcher()), []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.strictEqual(process.result.returned, error);
      });

      it("lets a continuation below the call catch an error the JS caller lets through", () => {
        function body() {
          return Scheduler.callEntry(buildThrower(error), []);
        }

        const process = Scheduler.spawn(buildCaller(body, buildCatcher()), []);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
        assert.strictEqual(process.result.caught, error);
      });

      it("fails the process when nothing catches an error of the call", () => {
        const process = Scheduler.spawn(
          () => Scheduler.callEntry(buildThrower(error), []),
          [],
        );

        Scheduler.run();

        assert.strictEqual(process.status, "failed");
        assert.strictEqual(process.error, error);
      });

      describe("ProcessExit", () => {
        const reason = Type.atom("my_reason");

        // A block that sends an exit signal with the reason to the current process.
        function exitSelf() {
          const process = Scheduler.current();
          Scheduler.exitSignal(process.pid, process, reason, "exit");

          return identity;
        }

        function assertProcessExit(thrown) {
          assert.instanceOf(thrown, ProcessExit);
          assert.deepStrictEqual(thrown.reason, reason);
        }

        it("throws a ProcessExit to the root process's JS caller, past the continuations that catch errors", () => {
          const catcher = sinon.spy();
          catcher.catches = true;

          assertProcessExit(catchFromCall(buildCaller(exitSelf, catcher)));
          assert.isFalse(catcher.called);
        });

        it("ends the process, past the continuations that catch errors in the call and below it", () => {
          const innerCatcher = sinon.spy();
          innerCatcher.catches = true;

          const outerCatcher = sinon.spy();
          outerCatcher.catches = true;

          function body() {
            return Scheduler.callEntry(buildCaller(exitSelf, innerCatcher), []);
          }

          const process = Scheduler.spawn(buildCaller(body, outerCatcher), []);

          Scheduler.run();

          assert.strictEqual(process.status, "exited");
          assert.deepStrictEqual(process.exitReason, reason);
          assert.isFalse(innerCatcher.called);
          assert.isFalse(outerCatcher.called);
        });

        it("is thrown by a pausable function JS code calls, and ends the process", () => {
          Interpreter.definePausableFunction(
            "call_entry_test",
            "exit_self",
            0,
            exitSelf,
          );
          const module =
            globalThis[Interpreter.moduleJsName("call_entry_test")];

          try {
            const catcher = sinon.spy();
            catcher.catches = true;

            const process = Scheduler.spawn(
              buildCaller(() => module["exit_self/0"](), catcher),
              [],
            );

            Scheduler.run();

            assert.strictEqual(process.status, "exited");
            assert.deepStrictEqual(process.exitReason, reason);
            assert.isFalse(catcher.called);

            assert.throws(() => module["exit_self/0"](), ProcessExit);
          } finally {
            delete globalThis[Interpreter.moduleJsName("call_entry_test")];
          }
        });
      });
    });
  });

  describe("isBusy()", () => {
    // Returns what isBusy() gives in the block.
    function busyReader(stack) {
      x[0] = Scheduler.isBusy();
      return stack.pop();
    }

    it("is false outside the loop", () => {
      assert.isFalse(Scheduler.isBusy());
    });

    it("is true while the loop runs, and false after it", () => {
      const process = Scheduler.spawn(busyReader, []);

      Scheduler.run();

      assert.isTrue(process.result);
      assert.isFalse(Scheduler.isBusy());
    });

    it("is true during a call from JS, and false after it", () => {
      assert.isTrue(Scheduler.callEntry(busyReader, []));
      assert.isFalse(Scheduler.isBusy());
    });

    it("is true while start() runs its process, and false after it", () => {
      assert.isTrue(Scheduler.start(pausable(busyReader), []));
      assert.isFalse(Scheduler.isBusy());
    });
  });

  describe("spawnDescribed()", () => {
    const erlang = Type.atom("erlang");
    const normal = Type.atom("normal");

    const applyEntry = (name, ...args) => ({
      type: "apply",
      module: erlang,
      name: Type.atom(name),
      args: Type.list(args),
    });

    const entry = applyEntry("self");

    const funEntry = (callable) => ({
      type: "fun",
      fun: syncFunFixture([], callable),
    });

    const integerMap = (values) =>
      new Map(
        Object.entries(values).map(([name, value]) => [
          name,
          Type.integer(value),
        ]),
      );

    afterEach(() => {
      ERTS.pageOrigin = null;
      ERTS.systemFlags.reset();
    });

    it("returns the PID of a queued process that gets the next number", () => {
      const pid1 = Scheduler.spawnDescribed(entry);
      const pid2 = Scheduler.spawnDescribed(entry);

      assert.deepStrictEqual(pid1, clientPid(3));
      assert.deepStrictEqual(pid2, clientPid(4));
      assert.strictEqual(Scheduler.lookup(pid1).status, "runnable");
      assert.isTrue(Scheduler.lookup(pid1).isQueued);
    });

    it("runs a fun", () => {
      const process = Scheduler.lookup(
        Scheduler.spawnDescribed(funEntry(() => Type.atom("my_result"))),
      );

      Scheduler.run();

      assert.deepStrictEqual(process.result, Type.atom("my_result"));
    });

    it("applies a function to its args", () => {
      const process = Scheduler.lookup(
        Scheduler.spawnDescribed(
          applyEntry("+", Type.integer(1), Type.integer(2)),
        ),
      );

      Scheduler.run();

      assert.deepStrictEqual(process.result, Type.integer(3));
    });

    it("starts the process here with the worker pool when no other slot is set", () => {
      ERTS.threads = Threads;

      try {
        const pid = Scheduler.spawnDescribed(entry);

        assert.deepStrictEqual(pid, clientPid(3));
        assert.strictEqual(Scheduler.lookup(pid).status, "runnable");
      } finally {
        ERTS.threads = null;
      }
    });

    it("gives the process the group leader and the origin of its parent", () => {
      const origin = {epoch: 1, actorKeyChanges: 0};
      ERTS.pageOrigin = () => origin;
      Scheduler.current().groupLeader = clientPid(100);

      const process = Scheduler.lookup(Scheduler.spawnDescribed(entry));

      assert.deepStrictEqual(process.groupLeader, clientPid(100));
      assert.strictEqual(process.origin, origin);
    });

    it("gives the process its parent", () => {
      let child = null;

      const pid = Scheduler.spawnDescribed(
        funEntry(() => {
          child = Scheduler.lookup(Scheduler.spawnDescribed(entry));
          return normal;
        }),
      );

      assert.strictEqual(Scheduler.lookup(pid).parent, ERTS.INIT_PID);

      Scheduler.run();

      assert.strictEqual(child.parent, pid);
    });

    it("gives a process that runs a fun the initial call erlang:apply/2", () => {
      const process = Scheduler.lookup(
        Scheduler.spawnDescribed(funEntry(() => normal)),
      );

      const call = CallStack.newFrame("erlang", "apply", 2);
      assert.deepStrictEqual(process.initialCall, call);
      assert.strictEqual(process.restingCall, process.initialCall);
    });

    it("gives a process that applies a function its call as the initial call", () => {
      const process = Scheduler.lookup(
        Scheduler.spawnDescribed(
          applyEntry("+", Type.integer(1), Type.integer(2)),
        ),
      );

      const call = CallStack.newFrame("erlang", "+", 2);
      assert.deepStrictEqual(process.initialCall, call);
      assert.strictEqual(process.restingCall, process.initialCall);
    });

    it("gives the process no flags, links or monitors by default", () => {
      const process = Scheduler.lookup(Scheduler.spawnDescribed(entry));

      assert.isNull(process.flags);
      assert.isNull(process.links);
      assert.isNull(process.monitoredBy);
    });

    it("gives the process the changed defaults of the flags", () => {
      ERTS.systemFlags.setProcessDefault("min_heap_size", Type.integer(1));

      const process = Scheduler.lookup(Scheduler.spawnDescribed(entry));

      assert.deepStrictEqual(process.flags, integerMap({min_heap_size: 1}));
    });

    it("puts the given flags over the changed defaults", () => {
      ERTS.systemFlags.setProcessDefault("min_heap_size", Type.integer(1));
      ERTS.systemFlags.setProcessDefault("fullsweep_after", Type.integer(2));

      const flags = integerMap({min_heap_size: 3, min_bin_vheap_size: 4});

      const process = Scheduler.lookup(
        Scheduler.spawnDescribed(entry, {flags: flags}),
      );

      assert.deepStrictEqual(
        process.flags,
        integerMap({
          min_heap_size: 3,
          fullsweep_after: 2,
          min_bin_vheap_size: 4,
        }),
      );

      // The caller's map isn't the process's.
      assert.strictEqual(flags.size, 2);

      assert.deepStrictEqual(
        ERTS.systemFlags.processDefault("min_heap_size"),
        Type.integer(1),
      );
    });

    for (const isPriority of [false, true]) {
      it(`links the process to its parent before it runs, with the priority option ${isPriority ? "on" : "off"}`, () => {
        const parent = Scheduler.current();

        const pid = Scheduler.spawnDescribed(entry, {
          link: {isPriority: isPriority},
        });

        assert.deepStrictEqual(
          [...parent.links.values()],
          [{pid: pid, priority: isPriority, unlinkId: null, relinkedId: null}],
        );

        assert.deepStrictEqual(
          [...Scheduler.lookup(pid).links.values()],
          [
            {
              pid: parent.pid,
              priority: false,
              unlinkId: null,
              relinkedId: null,
            },
          ],
        );
      });
    }

    it("monitors the process before it runs, with the given options", () => {
      const parent = Scheduler.current();
      const ref = ERTS.uniqueReference();
      const tag = Type.atom("my_tag");

      const pid = Scheduler.spawnDescribed(entry, {
        monitor: {ref: ref, options: {tag: tag}},
      });

      assert.strictEqual(Scheduler.lookup(pid).monitoredBy.size, 1);

      Scheduler.run();

      assert.deepStrictEqual(parent.mailbox.toArray(), [
        Type.tuple([tag, ref, Type.atom("process"), pid, normal]),
      ]);
    });

    it("links and monitors a process together", () => {
      const parent = Scheduler.current();
      parent.trapExit = true;
      const ref = ERTS.uniqueReference();

      const pid = Scheduler.spawnDescribed(entry, {
        link: {isPriority: false},
        monitor: {ref: ref, options: {}},
      });

      Scheduler.run();

      assert.deepStrictEqual(parent.mailbox.toArray(), [
        Type.tuple([Type.atom("EXIT"), pid, normal]),
        Type.tuple([Type.atom("DOWN"), ref, Type.atom("process"), pid, normal]),
      ]);
    });

    describe("start marker", () => {
      const originalStartMarker = Scheduler.startMarker;

      afterEach(() => {
        Scheduler.startMarker = originalStartMarker;
      });

      it("puts the start marker of the entry on the stack before the process runs", () => {
        const marker = (stack) => stack.pop();
        const startMarker = sinon.stub().returns(marker);
        Scheduler.startMarker = startMarker;

        const process = Scheduler.lookup(Scheduler.spawnDescribed(entry));

        sinon.assert.calledOnceWithExactly(startMarker, entry);
        assert.strictEqual(process.stack.length, 2);
        assert.strictEqual(process.stack[1], marker);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
      });

      it("puts nothing on the stack for an entry without a start marker", () => {
        Scheduler.startMarker = () => undefined;

        const process = Scheduler.lookup(Scheduler.spawnDescribed(entry));

        assert.strictEqual(process.stack.length, 1);
      });

      it("makes no process when the start marker's search fails", () => {
        const error = new RangeError("my message");
        Scheduler.startMarker = sinon.stub().throws(error);
        const count = Scheduler.processTable.size;

        assert.throws(
          () => Scheduler.spawnDescribed(entry),
          RangeError,
          "my message",
        );

        assert.strictEqual(Scheduler.processTable.size, count);
      });

      it("runs the process on a page without the code loader's script", () => {
        Scheduler.startMarker = null;

        const process = Scheduler.lookup(Scheduler.spawnDescribed(entry));
        assert.strictEqual(process.stack.length, 1);

        Scheduler.run();

        assert.strictEqual(process.status, "done");
      });
    });
  });

  describe("start()", () => {
    const kill = Type.atom("kill");
    const normal = Type.atom("normal");
    const reason = Type.atom("my_reason");

    // Awaits the promise, which has to be rejected, and returns the error.
    async function rejectionOf(promise) {
      assert.instanceOf(promise, Promise);

      try {
        await promise;
      } catch (error) {
        return error;
      }

      assert.fail("the promise wasn't rejected");
    }

    function assertExit(error, expectedReason) {
      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.kind, Type.atom("exit"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, expectedReason);
      assert.isTrue(Object.hasOwn(error, "message"));
    }

    // Starts a function that pauses, and returns its process with what start() returned.
    function startPausing(entry = pauser, opts = {}) {
      let process = null;

      const promise = Scheduler.start(
        pausable(() => {
          process = Scheduler.current();
          return entry;
        }),
        [],
        opts,
      );

      return {process, promise};
    }

    it("runs the process outside the place that can't wait it's called in", () => {
      const assertPlace = (place) =>
        assertBoxedError(
          () => Interpreter.raiseCantWaitHereError("wait"),
          "Hologram.MisuseError",
          buildCantWaitHereErrorMsg("wait", place),
        );

      Interpreter.withNoWaitPlace(
        () => "my place",
        () => {
          Scheduler.start(() => assertPlace(null), []);
          assertPlace("my place");
        },
      );
    });

    describe("a process that ends at once", () => {
      it("returns the result of a function that can pause", () => {
        const add = pausable((stack) => {
          x[0] = x[0] + x[1];
          return stack.pop();
        });

        assert.strictEqual(Scheduler.start(add, [4, 7]), 11);
      });

      it("returns the result of a plain function", () => {
        assert.strictEqual(
          Scheduler.start((a, b) => a + b, [4, 7]),
          11,
        );
      });

      it("throws the error of a function that can pause", () => {
        const error = new HologramBoxedError(reason);

        assert.strictEqual(
          thrownBy(() => Scheduler.start(pausable(buildThrower(error)), [])),
          error,
        );
      });

      it("throws the error of a plain function", () => {
        const error = new Error("my error");

        assert.strictEqual(
          thrownBy(() => Scheduler.start(buildThrower(error), [])),
          error,
        );
      });

      it("throws an error with its report built", () => {
        const error = thrownBy(() =>
          Scheduler.start(() => {
            throw new HologramBoxedError(reason, Type.atom("throw"));
          }, []),
        );

        assert.isTrue(Object.hasOwn(error, "message"));
      });

      it("throws the exit of the process, also a normal one", () => {
        for (const exitReason of [reason, normal]) {
          const error = thrownBy(() =>
            Scheduler.start(() => {
              throw new HologramBoxedError(exitReason, Type.atom("exit"));
            }, []),
          );

          assertExit(error, exitReason);
        }
      });

      it("throws an exit when the process kills itself through a link", () => {
        const linked = Scheduler.spawn(pauser, []);
        Scheduler.run();

        const error = thrownBy(() =>
          Scheduler.start(() => {
            const self = Scheduler.current();
            Scheduler.link(self, linked);
            Scheduler.exitSignal(self.pid, linked, reason, "exit");
          }, []),
        );

        assertExit(error, reason);
        assert.strictEqual(linked.status, "exited");
      });

      it("logs no crash", () => {
        assert.throws(() =>
          Scheduler.start(buildThrower(new Error("my error")), []),
        );

        sinon.assert.notCalled(consoleErrorStub);
      });

      it("closes the process", () => {
        let process = null;

        Scheduler.start(
          () => {
            process = Scheduler.current();
          },
          [],
          {switchIn: () => {}, switchOut: () => {}},
        );

        assert.strictEqual(process.status, "done");
        assert.deepStrictEqual(process.exitReason, normal);
        assert.isNull(process.stack);
        assert.isNull(process.switchIn);
        assert.isNull(process.switchOut);
        assert.isNull(Scheduler.lookup(process.pid));
      });
    });

    describe("a process that pauses", () => {
      it("resolves the promise with the result", async () => {
        const {process, promise} = startPausing();

        assert.instanceOf(promise, Promise);
        assert.strictEqual(process.status, "waiting");

        Scheduler.resume(process, [123]);

        assert.strictEqual(await promise, 123);
        assert.strictEqual(process.status, "done");
      });

      it("rejects the promise with the error, and logs no crash", async () => {
        const error = new Error("my error");

        const {process, promise} = startPausing(() =>
          Scheduler.pause(buildThrower(error)),
        );

        Scheduler.resume(process);

        assert.strictEqual(await rejectionOf(promise), error);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("rejects the promise with the exit of the process, also a normal one", async () => {
        for (const exitReason of [reason, normal]) {
          const {process, promise} = startPausing(() =>
            Scheduler.pause(() => {
              throw new HologramBoxedError(exitReason, Type.atom("exit"));
            }),
          );

          Scheduler.resume(process);

          assertExit(await rejectionOf(promise), exitReason);
        }
      });

      it("rejects the promise when another process kills it", async () => {
        const {process, promise} = startPausing();

        // The frame is of the killer, so the error mustn't have it.
        Scheduler.spawn((stack) => {
          CallStack.push(buildFrame("killer"));
          Scheduler.exitSignal(state.process.pid, process, kill, "exit");
          CallStack.pop();
          return stack.pop();
        }, []);

        const error = await rejectionOf(promise);

        assertExit(error, Type.atom("killed"));
        assert.deepStrictEqual(error.stacktrace, []);
        assert.strictEqual(process.status, "exited");
      });

      it("returns a promise when the process has resumed itself already", async () => {
        const promise = Scheduler.start(pausable(Scheduler.yield), []);

        assert.instanceOf(promise, Promise);
        assert.deepStrictEqual(await promise, Type.boolean(true));
      });

      it("settles the promise after the loop", async () => {
        const log = [];
        const {process, promise} = startPausing();

        Scheduler.resume(process);
        Scheduler.spawn(() => {
          log.push("other process");
          return state.stack.pop();
        }, []);

        await promise.then(() => log.push("settled"));

        assert.deepStrictEqual(log, ["other process", "settled"]);
      });

      it("never settles the promise once reset() dropped the process", async () => {
        const settled = sinon.spy();
        const {promise} = startPausing();
        promise.then(settled, settled);

        Scheduler.reset();
        await nextMacrotask();

        sinon.assert.notCalled(settled);
      });
    });

    describe("the running process", () => {
      it("runs as a process of its own, with its own call stack and dictionary", () => {
        const key = Type.atom("my_key");
        const outsideFrame = buildFrame("outside");
        const root = Scheduler.current();

        CallStack.push(outsideFrame);
        ProcessDictionary.put(key, 1);

        const seen = Scheduler.start(() => {
          const result = {
            frames: CallStack.snapshot(),
            pid: Scheduler.current().pid,
            stored: ProcessDictionary.get(key),
          };

          ProcessDictionary.put(key, 2);

          return result;
        }, []);

        assert.deepStrictEqual(seen, {
          frames: [],
          pid: clientPid(3),
          stored: undefined,
        });

        assert.strictEqual(Scheduler.current(), root);
        assert.deepStrictEqual(CallStack.snapshot(), [outsideFrame]);
        assert.strictEqual(ProcessDictionary.get(key), 1);
        assert.isNull(state.process);
        assert.isNull(state.stack);
        assert.strictEqual(x.length, 0);
      });

      it("takes the group leader of the root process", () => {
        const groupLeader = clientPid(99);
        Scheduler.current().groupLeader = groupLeader;

        const seen = Scheduler.start(() => Scheduler.current().groupLeader, []);

        assert.strictEqual(seen, groupLeader);
      });

      describe("origin", () => {
        const pageOrigin = {epoch: 1, actorKeyChanges: 0};
        const seenOrigin = () => Scheduler.current().origin;

        beforeEach(() => {
          ERTS.pageOrigin = () => pageOrigin;
        });

        afterEach(() => {
          ERTS.pageOrigin = null;
        });

        it("is the given one, also when it's null", () => {
          const origin = {epoch: 2, actorKeyChanges: 3};

          assert.strictEqual(
            Scheduler.start(seenOrigin, [], {origin: origin}),
            origin,
          );

          assert.isNull(Scheduler.start(seenOrigin, [], {origin: null}));
        });

        it("is the page's of the moment when none is given", () => {
          assert.strictEqual(Scheduler.start(seenOrigin, []), pageOrigin);
        });
      });
    });

    describe("other processes", () => {
      it("runs a process it spawned after the call, not in it", async () => {
        const spawned = Scheduler.start(() => {
          const process = Scheduler.spawn(identity, [123]);
          Scheduler.run();
          return process;
        }, []);

        assert.strictEqual(spawned.status, "runnable");

        await nextMacrotask();

        assert.strictEqual(spawned.status, "done");
      });

      it("runs a process it spawned also when the function throws", async () => {
        let spawned = null;

        assert.throws(() =>
          Scheduler.start(() => {
            spawned = Scheduler.spawn(identity, [123]);
            throw new Error("my error");
          }, []),
        );

        await nextMacrotask();

        assert.strictEqual(spawned.status, "done");
      });

      it("leaves the processes that are queued already to their own microtask", async () => {
        const queued = Scheduler.spawn(identity, [123]);
        const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");

        Scheduler.start(() => null, []);

        assert.strictEqual(queued.status, "runnable");
        sinon.assert.notCalled(queueMicrotaskSpy);

        await nextMacrotask();

        assert.strictEqual(queued.status, "done");
      });
    });

    it("throws what the loop throws, and lets the scheduler run again", async () => {
      const queued = Scheduler.spawn(identity, [123]);

      const swapStub = sinon.stub(CallStack, "swap").throws(new Error("boom"));

      assert.throws(() => Scheduler.start(identity, [123]), "boom");
      swapStub.restore();
      assert.isFalse(Scheduler.isBusy());

      await nextMacrotask();

      assert.strictEqual(queued.status, "done");
    });

    describe("called when busy", () => {
      const message =
        "can't start a process while other code of the scheduler runs";

      function assertRaises() {
        const fun = sinon.spy();
        const error = thrownBy(() => Scheduler.start(fun, []));

        assert.instanceOf(error, HologramInterpreterError);
        assert.strictEqual(error.message, message);
        sinon.assert.notCalled(fun);
      }

      it("raises in a spawned process, which goes on", () => {
        const process = Scheduler.spawn((stack) => {
          assertRaises();
          assert.strictEqual(state.process, process);
          return stack.pop();
        }, []);

        Scheduler.run();

        assert.isNull(process.error);
        assert.strictEqual(process.status, "done");
      });

      it("raises in a call from JS", () => {
        Scheduler.callEntry((stack) => {
          assertRaises();
          return stack.pop();
        }, []);
      });

      it("raises in a started process", () => {
        Scheduler.start(assertRaises, []);
      });
    });

    describe("switchIn and switchOut", () => {
      let log;
      let opts;

      beforeEach(() => {
        log = [];

        opts = {
          switchIn: () => log.push("in"),
          switchOut: () => log.push("out"),
        };
      });

      it("are called around the run of a process that ends at once", () => {
        Scheduler.start(() => log.push("run"), [], opts);

        assert.deepStrictEqual(log, ["in", "run", "out"]);
      });

      it("are called around the run of a process that fails", () => {
        assert.throws(() =>
          Scheduler.start(buildThrower(new Error("my error")), [], opts),
        );

        assert.deepStrictEqual(log, ["in", "out"]);
      });

      it("are called around each turn", async () => {
        const {process, promise} = startPausing(() => {
          log.push("turn 1");

          return Scheduler.pause((stack) => {
            log.push("turn 2");
            return stack.pop();
          });
        }, opts);

        assert.deepStrictEqual(log, ["in", "turn 1", "out"]);

        Scheduler.spawn((stack) => {
          log.push("other process");
          return stack.pop();
        }, []);
        Scheduler.resume(process);
        await promise;

        assert.deepStrictEqual(log, [
          "in",
          "turn 1",
          "out",
          "other process",
          "in",
          "turn 2",
          "out",
        ]);
      });

      it("aren't called when a signal ends the process while it waits", async () => {
        const {process, promise} = startPausing(pauser, opts);
        log.length = 0;

        Scheduler.exitSignal(ERTS.INIT_PID, process, kill, "exit");
        await rejectionOf(promise);

        assert.deepStrictEqual(log, []);
      });

      it("aren't given to a process it spawns", async () => {
        const spawned = Scheduler.start(
          () => Scheduler.spawn(identity, []),
          [],
          opts,
        );

        await nextMacrotask();

        assert.strictEqual(spawned.status, "done");
        assert.deepStrictEqual(log, ["in", "out"]);
      });

      it("aren't called when the loop throws before it runs the process", () => {
        const {process} = startPausing(pauser, opts);
        log.length = 0;

        Scheduler.resume(process);
        breakSwitch(process);

        assert.throws(() => Scheduler.run(), "boom");
        assert.deepStrictEqual(log, []);
      });

      it("give the process the registers also when switchIn calls compiled code", () => {
        const result = Scheduler.start(
          pausable((stack) => {
            x[0] = x[0] + x[1];
            return stack.pop();
          }),
          [4, 7],
          {switchIn: () => Scheduler.callEntry(identity, [1])},
        );

        assert.strictEqual(result, 11);
      });

      it("let compiled code that switchIn calls catch errors", () => {
        const error = new HologramBoxedError(Type.atom("my_reason"));
        let result = null;

        Scheduler.start(() => null, [], {
          switchIn: () => {
            result = Scheduler.callEntry(
              buildCaller(buildThrower(error), buildCatcher()),
              [],
            );
          },
        });

        assert.deepStrictEqual(result, {caught: error});
      });

      it("fail the process with the report of the error when switchIn throws", () => {
        const error = new HologramBoxedError(Type.atom("my_reason"));
        const fun = sinon.spy();

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.start(fun, [], {...opts, switchIn: buildThrower(error)}),
          ),
          error,
        );

        assert.isTrue(Object.hasOwn(error, "message"));
        assert.deepStrictEqual(log, ["out"]);
        sinon.assert.notCalled(fun);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("fail the process with the report of the error when switchOut throws", () => {
        const error = new HologramBoxedError(Type.atom("my_reason"));
        let process = null;

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.start(
              () => {
                process = Scheduler.current();
                return 123;
              },
              [],
              {switchOut: buildThrower(error)},
            ),
          ),
          error,
        );

        assert.isTrue(Object.hasOwn(error, "message"));
        assert.strictEqual(process.status, "failed");
        assert.isNull(process.result);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("fail a process that pauses when switchOut throws", () => {
        const error = new Error("my error");
        let process = null;

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.start(
              pausable(() => {
                process = Scheduler.current();
                return pauser;
              }),
              [],
              {switchOut: buildThrower(error)},
            ),
          ),
          error,
        );

        assert.strictEqual(process.status, "failed");
        assert.isNull(Scheduler.lookup(process.pid));
      });

      it("fail a process that yields when switchOut throws, and it doesn't run again", async () => {
        const error = new Error("my error");
        const continued = sinon.spy();

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.start(
              pausable((stack) => {
                stack.push(continued);
                return Scheduler.yield;
              }),
              [],
              {switchOut: buildThrower(error)},
            ),
          ),
          error,
        );

        await nextMacrotask();

        sinon.assert.notCalled(continued);
      });

      it("fail a process in a receive with a timeout when switchOut throws, and the timer is dropped", () => {
        const error = new Error("my error");
        let process = null;

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.start(
              pausable(() => {
                process = Scheduler.current();
                return Scheduler.waitForMessage(identity, 1, identity);
              }),
              [],
              {switchOut: buildThrower(error)},
            ),
          ),
          error,
        );

        assert.strictEqual(process.status, "failed");
        assert.isNull(process.receiveTimer);
      });

      it("log the error of switchOut with its report also with the deferring flag on", () => {
        const error = new HologramBoxedError(Type.atom("my_reason"));
        let hasReport = null;
        let isDeferring = null;

        consoleErrorStub.callsFake((_title, logged) => {
          hasReport = Object.hasOwn(logged, "message");
        });

        HologramBoxedError.deferring = true;

        try {
          thrownBy(() =>
            Scheduler.start(buildThrower(new Error("my error")), [], {
              switchOut: () => {
                throw error;
              },
            }),
          );

          isDeferring = HologramBoxedError.deferring;
        } finally {
          HologramBoxedError.deferring = false;
        }

        assert.isTrue(hasReport);
        assert.isTrue(isDeferring);
      });

      it("reject the promise when switchOut throws in a later run", async () => {
        const error = new Error("my error");
        const {process, promise} = startPausing();
        process.switchOut = buildThrower(error);

        Scheduler.resume(process, [123]);
        Scheduler.run();

        assert.strictEqual(await rejectionOf(promise), error);
        assert.strictEqual(process.status, "failed");
        assert.isFalse(Scheduler.isBusy());
      });

      it("run as the process and as the root process", () => {
        let process = null;
        let switchedIn = null;
        let switchedOut = null;

        Scheduler.start(
          () => {
            process = Scheduler.current();
          },
          [],
          {
            switchIn: () => {
              switchedIn = Scheduler.current();
            },
            switchOut: () => {
              switchedOut = Scheduler.current();
            },
          },
        );

        assert.strictEqual(switchedIn, process);
        assert.strictEqual(switchedOut, Scheduler.current());
      });
    });
  });

  describe("resident processes", () => {
    const kill = Type.atom("kill");
    const normal = Type.atom("normal");
    const reason = Type.atom("my_reason");

    const currentProcess = () => Scheduler.current();

    // A function that pauses, and returns the value it's resumed with.
    const pausing = pausable(pauser);

    let process;
    let onDroppedMessage;

    beforeEach(() => {
      onDroppedMessage = sinon.spy();
      process = Scheduler.createResident(onDroppedMessage);
    });

    // Awaits the promise, which has to be rejected, and returns the error.
    async function rejectionOf(promise) {
      assert.instanceOf(promise, Promise);

      return promise.then(
        () => assert.fail("the promise wasn't rejected"),
        (error) => error,
      );
    }

    function assertExit(error, expectedReason) {
      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.kind, Type.atom("exit"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, expectedReason);
      assert.isTrue(Object.hasOwn(error, "message"));
    }

    function assertEnded(status, expectedReason) {
      assert.strictEqual(process.status, status);
      assert.deepStrictEqual(process.exitReason, expectedReason);
      assert.isNull(Scheduler.lookup(process.pid));
    }

    function assertSwitchOutLogged(error) {
      sinon.assert.calledOnceWithExactly(
        consoleErrorStub,
        "The switchOut of process #PID<0.3.0> raised an exception\n",
        error,
      );
    }

    // The exit reason of a process that failed with a JS error with the message.
    function jsErrorReason(message) {
      return Type.tuple([
        Type.tuple([Type.atom("js_error"), Type.bitstring(message)]),
        Type.list(),
      ]);
    }

    function assertIdle() {
      assert.strictEqual(process.status, "idle");
      assert.isNull(process.exitReason);
      assert.strictEqual(Scheduler.lookup(process.pid), process);
    }

    // Spawns a waiting process linked to the resident one.
    function spawnLinked(opts = {}) {
      const linked = spawnWaiting(pauser);
      linked.trapExit = opts.trapExit ?? false;
      Scheduler.link(process, linked);

      return linked;
    }

    describe("createResident()", () => {
      it("makes a live process that runs nothing", async () => {
        await nextMacrotask();

        assertIdle();
        assert.isTrue(process.isResident);
        assert.isFalse(process.isQueued);
        assert.deepStrictEqual(process.pid, clientPid(3));
        assert.deepStrictEqual(process.stack, []);
      });

      it("raises when busy", () => {
        const error = thrownBy(() =>
          Scheduler.start(() => Scheduler.createResident(onDroppedMessage), []),
        );

        assert.instanceOf(error, HologramInterpreterError);

        assert.strictEqual(
          error.message,
          "can't make a resident process while other code of the scheduler runs",
        );
      });
    });

    describe("runIn()", () => {
      it("runs each turn in the same process, which keeps its dictionary and flags", () => {
        const key = Type.atom("my_key");

        const seen1 = Scheduler.runIn(process, () => {
          ProcessDictionary.put(key, 1);
          Scheduler.current().trapExit = true;
          return Scheduler.current();
        }, []);

        assertIdle();
        assert.isUndefined(ProcessDictionary.get(key));

        const seen2 = Scheduler.runIn(
          process,
          () => [
            Scheduler.current(),
            ProcessDictionary.get(key),
            Scheduler.current().trapExit,
          ],
          [],
        );

        assert.strictEqual(seen1, process);
        assert.deepStrictEqual(seen2, [process, 1, true]);
        assertIdle();
      });

      it("returns the result of a function that can pause", () => {
        const add = pausable((stack) => {
          x[0] = x[0] + x[1];
          return stack.pop();
        });

        assert.strictEqual(Scheduler.runIn(process, add, [4, 7]), 11);
        assert.isNull(process.result);
        assert.deepStrictEqual(process.stack, []);
      });

      it("returns the result of a plain function", () => {
        assert.strictEqual(
          Scheduler.runIn(process, (a, b) => a + b, [4, 7]),
          11,
        );
      });

      it("throws the error of the function, which ends the process, and logs no crash", () => {
        const error = new HologramBoxedError(reason);

        assert.strictEqual(
          thrownBy(() => Scheduler.runIn(process, buildThrower(error), [])),
          error,
        );

        assert.isTrue(Object.hasOwn(error, "message"));
        assertEnded("failed", Type.tuple([reason, Type.list()]));
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("returns a promise of the result when the function pauses", async () => {
        const promise = Scheduler.runIn(process, pausing, []);

        assert.instanceOf(promise, Promise);
        assert.strictEqual(process.status, "waiting");

        Scheduler.resume(process, [123]);

        assert.strictEqual(await promise, 123);
        assertIdle();

        assert.strictEqual(
          Scheduler.runIn(process, currentProcess, []),
          process,
        );
      });

      it("rejects the promise with the error, which ends the process, and logs no crash", async () => {
        const error = new Error("my error");

        const promise = Scheduler.runIn(
          process,
          pausable(() => Scheduler.pause(buildThrower(error))),
          [],
        );

        Scheduler.resume(process);

        assert.strictEqual(await rejectionOf(promise), error);
        assert.strictEqual(process.status, "failed");
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("rejects the promise when an exit signal ends the process", async () => {
        const promise = Scheduler.runIn(process, pausing, []);
        Scheduler.exitSignal(ERTS.INIT_PID, process, kill, "exit");

        assertExit(await rejectionOf(promise), Type.atom("killed"));
        assertEnded("exited", Type.atom("killed"));
      });

      it("resolves the promise also when an exit signal ends the process right after the turn", async () => {
        const promise = Scheduler.runIn(process, pausing, []);
        Scheduler.resume(process, [123]);
        Scheduler.run();
        assertIdle();

        Scheduler.exitSignal(ERTS.INIT_PID, process, kill, "exit");

        assert.strictEqual(await promise, 123);
        assertEnded("exited", Type.atom("killed"));
      });

      it("ends the process on a normal exit, which leaves a linked one alive", () => {
        const linked = spawnLinked();

        const error = thrownBy(() =>
          Scheduler.runIn(process, () => {
            throw new HologramBoxedError(normal, Type.atom("exit"));
          }, []),
        );

        assertExit(error, normal);
        assertEnded("failed", normal);
        assert.strictEqual(linked.status, "waiting");
      });

      it("keeps linked processes and ETS tables after a turn, until the process crashes", () => {
        try {
          let linked;
          let table;

          Scheduler.runIn(process, () => {
            linked = Scheduler.spawn(pauser, []);
            Scheduler.link(Scheduler.current(), linked);

            table = EtsTables.create({
              hasDecentralizedCounters: false,
              hasReadConcurrency: false,
              heir: null,
              isCompressed: false,
              isNamed: false,
              keypos: 1,
              name: Type.atom("my_table"),
              protection: "protected",
              type: "set",
              writeConcurrency: false,
            });
          }, []);

          Scheduler.run();

          assert.strictEqual(linked.status, "waiting");
          assert.strictEqual(EtsTables.owned.size, 1);
          assert.isOk(table);

          assert.throws(() =>
            Scheduler.runIn(process, buildThrower(new Error("my error")), []),
          );

          assert.strictEqual(linked.status, "exited");
          assert.strictEqual(EtsTables.owned.size, 0);
        } finally {
          Scheduler.reset();
        }
      });

      it("keeps the registered name, the group leader and the aliases", () => {
        const name = Type.atom("my_name");
        const ref = ERTS.uniqueReference();
        const groupLeader = clientPid(99);

        Scheduler.runIn(process, () => {
          const self = Scheduler.current();
          self.groupLeader = groupLeader;
          Scheduler.register(name, self);
          Scheduler.alias(self, ref, "explicit_unalias", false);
        }, []);

        assert.strictEqual(Scheduler.lookupName(name), process);
        assert.strictEqual(process.groupLeader, groupLeader);
        assert.strictEqual(Scheduler.lookupAlias(ref).process, process);
      });

      it("keeps monitors and message timers, whose messages a later turn can receive", async () => {
        const target = spawnWaiting(pauser);
        const ref = ERTS.uniqueReference();
        const message = Type.atom("my_message");

        Scheduler.runIn(process, () => {
          Scheduler.monitor(
            process,
            target,
            ref,
            Type.atom("process"),
            target.pid,
          );

          Scheduler.startTimer(
            ERTS.uniqueReference(),
            process.pid,
            message,
            performance.now() + 10,
          );
        }, []);

        const promise = Scheduler.runIn(
          process,
          pausable(receiver((term) => term === message)),
          [],
        );

        Scheduler.exitSignal(ERTS.INIT_PID, target, reason, "exit");

        assert.strictEqual(process.mailbox.length, 1);
        assert.strictEqual(await promise, message);
      });

      it("gives the origin, switchIn and switchOut only to its own turn", async () => {
        const log = [];
        const seenOrigin = () => Scheduler.current().origin;
        const origin1 = {epoch: 1, actorKeyChanges: 0};
        const origin2 = {epoch: 2, actorKeyChanges: 3};

        const buildOpts = (origin, name) => ({
          origin,
          switchIn: () => log.push(`${name} in`),
          switchOut: () => log.push(`${name} out`),
        });

        assert.strictEqual(
          Scheduler.runIn(process, seenOrigin, [], buildOpts(origin1, "1")),
          origin1,
        );

        assert.isNull(process.switchIn);
        assert.isNull(process.switchOut);

        const promise = Scheduler.runIn(
          process,
          pausable(() => Scheduler.pause(() => finishWith(seenOrigin()))),
          [],
          buildOpts(origin2, "2"),
        );

        Scheduler.resume(process);

        assert.strictEqual(await promise, origin2);
        assert.isNull(Scheduler.runIn(process, seenOrigin, []));

        assert.deepStrictEqual(log, [
          "1 in",
          "1 out",
          "2 in",
          "2 out",
          "2 in",
          "2 out",
        ]);

        function finishWith(value) {
          x[0] = value;
          return state.stack.pop();
        }
      });

      it("doesn't show the messages and the markers an earlier turn left", () => {
        const message = Type.atom("my_message");

        Scheduler.runIn(process, () => {
          Scheduler.send(process.pid, message);
          Scheduler.bindMarker(
            Scheduler.reserveMarker(),
            ERTS.uniqueReference(),
          );
          Scheduler.nextMessage();
        }, []);

        assert.strictEqual(process.mailbox.length, 0);
        assert.deepStrictEqual(process.mailbox.markers, []);

        // The cursor has to be at the start too.
        const seen = Scheduler.runIn(process, () => {
          Scheduler.send(process.pid, reason);
          return Scheduler.peekMessage();
        }, []);

        assert.strictEqual(seen, reason);
      });

      it("doesn't show a message sent between turns", () => {
        Scheduler.send(process.pid, Type.atom("my_message"));

        assertIdle();
        assert.isUndefined(
          Scheduler.runIn(process, () => Scheduler.peekMessage(), []),
        );
      });

      it("drops the receive timer and the call stack frames of a turn that left them", async () => {
        const clock = sinon.useFakeTimers({
          toFake: ["performance", "setTimeout", "clearTimeout"],
        });

        try {
          const promise = Scheduler.runIn(
            process,
            pausable(() => {
              CallStack.push(buildFrame("left"));

              return Scheduler.waitForMessage(identity, 100, identity);
            }),
            [],
          );

          // Wakes the process without ending the receive.
          Scheduler.send(process.pid, reason);
          await promise;

          assert.isNull(process.receiveTimer);
          assert.isNull(process.timeoutNext);
          assert.deepStrictEqual(process.frames, []);
          assert.strictEqual(clock.countTimers(), 0);
        } finally {
          clock.restore();
        }
      });

      it("keeps nothing of a wait that the function started before it returned", async () => {
        const waitThenReturn = pausable((stack) => {
          Scheduler.waitForMessage(identity);
          return stack.pop();
        });

        Scheduler.runIn(process, waitThenReturn, []);

        assertIdle();
        assert.isNull(process.next);
        assert.isFalse(process.waitingForMessage);

        const promise = Scheduler.runIn(process, pausing, []);
        Scheduler.resume(process, [123]);

        assert.strictEqual(await promise, 123);
      });

      it("ends the turn, not the process, when a hibernated function returns", async () => {
        globalThis.Erlang_My_Resident = {"wake/0": () => 123};

        try {
          const promise = Scheduler.runIn(
            process,
            pausable(Scheduler.hibernate),
            [Type.atom("my_resident"), Type.atom("wake"), Type.list()],
          );

          assert.strictEqual(process.status, "waiting");
          Scheduler.send(process.pid, reason);

          assert.strictEqual(await promise, 123);
          assertIdle();
        } finally {
          delete globalThis.Erlang_My_Resident;
        }
      });

      it("doesn't count as a spawned process", () => {
        assert.isFalse(
          Scheduler.runIn(
            process,
            () => Scheduler.isSpawnedProcessRunning(),
            [],
          ),
        );
      });

      it("waits for the last suspend of a process suspended while idle", async () => {
        const suspender = spawnWaiting(pauser);
        const fun = sinon.spy(() => 123);

        Scheduler.suspend(suspender, process);
        const promise = Scheduler.runIn(process, fun, []);
        await nextMacrotask();

        assert.instanceOf(promise, Promise);
        assert.strictEqual(process.status, "runnable");
        sinon.assert.notCalled(fun);

        Scheduler.unsuspend(suspender, process);

        assert.strictEqual(await promise, 123);
        assertIdle();
      });

      it("isn't run by the end of a suspend while it's idle", async () => {
        const suspender = spawnWaiting(pauser);

        Scheduler.suspend(suspender, process);
        Scheduler.unsuspend(suspender, process);
        await nextMacrotask();

        assertIdle();
        assert.isFalse(process.isQueued);
      });

      it("fails the process when switchIn throws", () => {
        const error = new Error("boom");
        const linked = spawnLinked();

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.runIn(process, currentProcess, [], {
              switchIn: buildThrower(error),
            }),
          ),
          error,
        );

        assert.strictEqual(process.error, error);
        assertEnded("failed", jsErrorReason("boom"));
        assert.strictEqual(linked.status, "exited");
        assert.isFalse(Scheduler.isBusy());
      });

      it("rejects the promise when switchIn throws in a later run of the turn", async () => {
        const error = new Error("boom");
        const promise = Scheduler.runIn(process, pausing, []);

        process.switchIn = buildThrower(error);
        Scheduler.resume(process);
        Scheduler.run();

        assert.strictEqual(await rejectionOf(promise), error);
        assertEnded("failed", jsErrorReason("boom"));
      });

      it("fails the process with the error of switchIn when switchOut throws too", () => {
        const error = new Error("boom");
        const switchOutError = new Error("boom out");

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.runIn(process, currentProcess, [], {
              switchIn: buildThrower(error),
              switchOut: buildThrower(switchOutError),
            }),
          ),
          error,
        );

        assertEnded("failed", jsErrorReason("boom"));
        assertSwitchOutLogged(switchOutError);
      });

      it("gives linked processes the reason of an exit signal sent in switchIn", () => {
        const linked = spawnLinked();

        const error = thrownBy(() =>
          Scheduler.runIn(process, currentProcess, [], {
            switchIn: () =>
              Scheduler.exitSignal(ERTS.INIT_PID, process, kill, "exit"),
          }),
        );

        const killed = Type.atom("killed");
        assertExit(error, killed);
        assertEnded("exited", killed);
        assert.deepStrictEqual(linked.exitReason, killed);
      });

      it("fails the process when switchOut throws after the function returned", () => {
        const error = new Error("boom");

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.runIn(process, () => 123, [], {
              switchOut: buildThrower(error),
            }),
          ),
          error,
        );

        assertEnded("failed", jsErrorReason("boom"));
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("keeps the exit of a turn that an exit signal ended when switchOut throws", () => {
        const switchOutError = new Error("boom");

        const error = thrownBy(() =>
          Scheduler.runIn(
            process,
            () => Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit"),
            [],
            {switchOut: buildThrower(switchOutError)},
          ),
        );

        assertExit(error, reason);
        assertEnded("exited", reason);
        assertSwitchOutLogged(switchOutError);
      });

      it("rejects the promise of a paused turn that an exit signal ended when switchOut throws", async () => {
        const switchOutError = new Error("boom");

        const promise = Scheduler.runIn(
          process,
          pausable(() =>
            Scheduler.pause(() =>
              Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit"),
            ),
          ),
          [],
        );

        process.switchOut = buildThrower(switchOutError);
        Scheduler.resume(process);
        Scheduler.run();

        assertExit(await rejectionOf(promise), reason);
        assertEnded("exited", reason);
        assertSwitchOutLogged(switchOutError);
      });

      it("keeps the error of the function when switchOut throws", () => {
        const error = new Error("my error");
        const switchOutError = new HologramBoxedError(reason);

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.runIn(process, buildThrower(error), [], {
              switchOut: buildThrower(switchOutError),
            }),
          ),
          error,
        );

        assertEnded("failed", jsErrorReason("my error"));
        assertSwitchOutLogged(switchOutError);
        assert.isTrue(Object.hasOwn(switchOutError, "message"));
      });

      it("ends the process also when logging the error of switchOut throws", () => {
        const error = new Error("my error");
        consoleErrorStub.throws(new Error("console error"));

        assert.strictEqual(
          thrownBy(() =>
            Scheduler.runIn(process, buildThrower(error), [], {
              switchOut: buildThrower(new Error("boom")),
            }),
          ),
          error,
        );

        assertEnded("failed", jsErrorReason("my error"));
      });

      it("raises when busy, and the process stays idle", () => {
        const fun = sinon.spy();

        const error = thrownBy(() =>
          Scheduler.start(() => Scheduler.runIn(process, fun, []), []),
        );

        assert.instanceOf(error, HologramInterpreterError);

        assert.strictEqual(
          error.message,
          "can't run a function in a process while other code of the scheduler runs",
        );

        sinon.assert.notCalled(fun);
        assertIdle();
      });

      it("raises for a process in a turn, which goes on", async () => {
        const fun = sinon.spy();
        const promise = Scheduler.runIn(process, pausing, []);
        const error = thrownBy(() => Scheduler.runIn(process, fun, []));

        assert.instanceOf(error, HologramInterpreterError);

        assert.strictEqual(
          error.message,
          "can't run a function in a process that is waiting, not idle",
        );

        Scheduler.resume(process, [123]);

        assert.strictEqual(await promise, 123);
        sinon.assert.notCalled(fun);
      });

      it("raises for a process that has ended", () => {
        Scheduler.stopResident(process, reason);

        assert.throws(
          () => Scheduler.runIn(process, currentProcess, []),
          HologramInterpreterError,
          "can't run a function in a process that is exited, not idle",
        );
      });
    });

    describe("dropped messages", () => {
      const message1 = Type.atom("my_message_1");
      const message2 = Type.atom("my_message_2");

      const droppedMessages = () =>
        onDroppedMessage.args.map(([message]) => message);

      function assertNotReceived() {
        assert.isUndefined(
          Scheduler.runIn(process, () => Scheduler.peekMessage(), []),
        );
      }

      it("reports the ones left at the end of a turn, once the loop has ended", () => {
        const seen = [];

        onDroppedMessage = sinon.spy(() =>
          seen.push([
            Scheduler.isBusy(),
            Scheduler.current().pid,
            process.status,
          ]),
        );

        process = Scheduler.createResident(onDroppedMessage);

        Scheduler.runIn(process, () => {
          Scheduler.send(process.pid, message1);
          Scheduler.send(process.pid, message2);
        }, []);

        assert.deepStrictEqual(droppedMessages(), [message1, message2]);

        assert.deepStrictEqual(seen, [
          [false, ERTS.INIT_PID, "idle"],
          [false, ERTS.INIT_PID, "idle"],
        ]);

        assertNotReceived();
        sinon.assert.calledTwice(onDroppedMessage);
      });

      it("doesn't report a message that the turn received", async () => {
        const promise = Scheduler.runIn(
          process,
          pausable(receiver((term) => term === message2)),
          [],
        );

        Scheduler.send(process.pid, message1);
        Scheduler.send(process.pid, message2);
        await promise;

        assert.deepStrictEqual(droppedMessages(), [message1]);
      });

      it("reports the ones left by a turn that stopResident() was called in", () => {
        Scheduler.runIn(process, () => {
          Scheduler.send(process.pid, message1);
          Scheduler.stopResident(process, reason);
        }, []);

        assertEnded("exited", reason);
        assert.deepStrictEqual(droppedMessages(), [message1]);
      });

      it("doesn't report the ones left by a turn that fails", async () => {
        assert.throws(() =>
          Scheduler.runIn(process, () => {
            Scheduler.send(process.pid, message1);
            throw new Error("my error");
          }, []),
        );

        await nextMacrotask();

        sinon.assert.notCalled(onDroppedMessage);
        assert.isNull(process.onDroppedMessage);
      });

      it("reports the ones sent while idle in a microtask, in order", async () => {
        const ref = ERTS.uniqueReference();
        const name = Type.atom("my_name");
        Scheduler.alias(process, ref, "explicit_unalias", false);
        Scheduler.register(name, process);

        Scheduler.send(process.pid, message1);
        Scheduler.sendToAlias(ref, message2);
        Scheduler.sendToName(name, reason);

        sinon.assert.notCalled(onDroppedMessage);
        await nextMacrotask();

        assert.deepStrictEqual(droppedMessages(), [message1, message2, reason]);
        assertNotReceived();
      });

      it("reports one sent by another process while idle once the loop has ended", () => {
        Scheduler.spawn(() => {
          Scheduler.send(process.pid, message1);
          sinon.assert.notCalled(onDroppedMessage);
          return state.stack.pop();
        }, []);

        Scheduler.run();

        assert.deepStrictEqual(droppedMessages(), [message1]);
        sinon.assert.notCalled(consoleErrorStub);
      });

      it("reports one sent while idle also when the process ends before the report", async () => {
        Scheduler.send(process.pid, message1);
        Scheduler.stopResident(process, reason);
        await nextMacrotask();

        assert.deepStrictEqual(droppedMessages(), [message1]);
      });

      it("reports the DOWN of a monitor that fires while idle", async () => {
        const target = spawnWaiting(pauser);
        const ref = ERTS.uniqueReference();

        Scheduler.runIn(
          process,
          () =>
            Scheduler.monitor(
              process,
              target,
              ref,
              Type.atom("process"),
              target.pid,
            ),
          [],
        );

        Scheduler.exitSignal(ERTS.INIT_PID, target, reason, "exit");
        await nextMacrotask();

        assert.deepStrictEqual(droppedMessages(), [
          Type.tuple([
            Type.atom("DOWN"),
            ref,
            Type.atom("process"),
            target.pid,
            reason,
          ]),
        ]);

        assertNotReceived();
      });

      it("reports the EXIT of a linked process when it traps exits", async () => {
        process.trapExit = true;
        const linked = spawnLinked();

        Scheduler.exitSignal(ERTS.INIT_PID, linked, reason, "exit");
        await nextMacrotask();

        assertIdle();

        assert.deepStrictEqual(droppedMessages(), [
          Type.tuple([Type.atom("EXIT"), linked.pid, reason]),
        ]);

        assertNotReceived();
      });

      it("reports the message of a timer that fires while idle", async () => {
        Scheduler.runIn(
          process,
          () =>
            Scheduler.startTimer(
              ERTS.uniqueReference(),
              process.pid,
              message1,
              performance.now() + 1,
            ),
          [],
        );

        sinon.assert.notCalled(onDroppedMessage);
        await new Promise((resolve) => setTimeout(resolve, 20));

        assert.deepStrictEqual(droppedMessages(), [message1]);
        assertNotReceived();
      });

      it("doesn't report the ones left by a turn that an exit signal ends", async () => {
        const promise = Scheduler.runIn(process, pausing, []);
        Scheduler.send(process.pid, message1);
        Scheduler.exitSignal(ERTS.INIT_PID, process, kill, "exit");

        assertExit(await rejectionOf(promise), Type.atom("killed"));
        sinon.assert.notCalled(onDroppedMessage);
      });

      it("reports a message that the function itself makes another process drop", () => {
        const other = Scheduler.createResident(() =>
          Scheduler.send(process.pid, message2),
        );

        Scheduler.runIn(other, () => Scheduler.send(other.pid, message1), []);

        assert.deepStrictEqual(droppedMessages(), [message2]);
      });

      it("keeps the order when the function runs another turn, and ends each report before the next", () => {
        const log = [];

        onDroppedMessage = sinon.spy((message) => {
          log.push(["start", message]);

          if (message === message1) {
            Scheduler.runIn(
              process,
              () => Scheduler.send(process.pid, reason),
              [],
            );
          }

          log.push(["end", message]);
        });

        process = Scheduler.createResident(onDroppedMessage);

        Scheduler.runIn(process, () => {
          Scheduler.send(process.pid, message1);
          Scheduler.send(process.pid, message2);
        }, []);

        assert.deepStrictEqual(log, [
          ["start", message1],
          ["end", message1],
          ["start", message2],
          ["end", message2],
          ["start", reason],
          ["end", reason],
        ]);
      });

      it("keeps the order of many messages when reports add more", async () => {
        const count = 100;

        onDroppedMessage = sinon.spy((message) => {
          if (message < count) {
            Scheduler.send(process.pid, Type.integer(message + count));
          }
        });

        process = Scheduler.createResident(onDroppedMessage);

        for (let i = 0; i < count; ++i) {
          Scheduler.send(process.pid, Type.integer(i));
        }

        await nextMacrotask();

        assert.deepStrictEqual(
          droppedMessages(),
          Array.from({length: count * 2}, (_item, i) => Type.integer(i)),
        );
      });

      it("stops when the function calls reset(), and reports later messages again", async () => {
        onDroppedMessage = sinon.spy(() => Scheduler.reset());
        process = Scheduler.createResident(onDroppedMessage);

        Scheduler.send(process.pid, message1);
        Scheduler.send(process.pid, message2);
        await nextMacrotask();

        assert.deepStrictEqual(droppedMessages(), [message1]);

        process = Scheduler.createResident(onDroppedMessage);
        Scheduler.send(process.pid, reason);
        await nextMacrotask();

        assert.deepStrictEqual(droppedMessages(), [message1, reason]);
      });

      it("still returns a promise from a call that paused when the function ends its process", async () => {
        const other = Scheduler.createResident(() =>
          Scheduler.exitSignal(ERTS.INIT_PID, process, kill, "exit"),
        );

        const promise = Scheduler.runIn(
          process,
          pausable(() => {
            Scheduler.send(other.pid, message1);
            return Scheduler.pause(identity);
          }),
          [],
        );

        assertEnded("exited", Type.atom("killed"));
        assertExit(await rejectionOf(promise), Type.atom("killed"));
      });

      it("calls the function with the deferring flag off, and puts the flag back", () => {
        const seen = [];

        process = Scheduler.createResident(() =>
          seen.push(HologramBoxedError.deferring),
        );

        HologramBoxedError.deferring = true;

        try {
          Scheduler.runIn(
            process,
            () => Scheduler.send(process.pid, message1),
            [],
          );

          assert.isTrue(HologramBoxedError.deferring);
        } finally {
          HologramBoxedError.deferring = false;
        }

        assert.deepStrictEqual(seen, [false]);
      });

      it("doesn't report the ones dropped before reset()", async () => {
        Scheduler.send(process.pid, message1);
        Scheduler.reset();
        await nextMacrotask();

        sinon.assert.notCalled(onDroppedMessage);
      });

      describe("when the function throws", () => {
        const error = new Error("boom");

        beforeEach(() => {
          onDroppedMessage = sinon.stub().throws(error);
          process = Scheduler.createResident(onDroppedMessage);
        });

        it("doesn't fail the sender or the next report, and logs the error", () => {
          const sender = Scheduler.spawn(() => {
            Scheduler.send(process.pid, message1);
            Scheduler.send(process.pid, message2);
            x[0] = 123;
            return state.stack.pop();
          }, []);

          Scheduler.run();

          assert.strictEqual(sender.status, "done");
          assert.strictEqual(sender.result, 123);
          assert.deepStrictEqual(droppedMessages(), [message1, message2]);
          sinon.assert.calledTwice(consoleErrorStub);

          sinon.assert.alwaysCalledWithExactly(
            consoleErrorStub,
            "The onDroppedMessage of process #PID<0.4.0> raised an exception\n",
            error,
          );
        });

        it("logs an error that came without its report with the report", () => {
          const underived = HologramBoxedError.underived(reason);
          onDroppedMessage.throws(underived);

          Scheduler.runIn(
            process,
            () => Scheduler.send(process.pid, message1),
            [],
          );

          sinon.assert.calledOnce(consoleErrorStub);
          assert.strictEqual(consoleErrorStub.firstCall.args[1], underived);
          assert.isTrue(Object.hasOwn(underived, "message"));
        });

        it("logs an error whose report can't be built", () => {
          const frozen = Object.freeze(HologramBoxedError.underived(reason));
          onDroppedMessage.throws(frozen);

          Scheduler.runIn(
            process,
            () => Scheduler.send(process.pid, message1),
            [],
          );

          sinon.assert.calledOnce(consoleErrorStub);
          assert.strictEqual(consoleErrorStub.firstCall.args[1], frozen);
        });

        it("returns the result of the turn, also when console.error throws", () => {
          consoleErrorStub.throws(new Error("console error"));

          const result = Scheduler.runIn(process, () => {
            Scheduler.send(process.pid, message1);
            return 123;
          }, []);

          assert.strictEqual(result, 123);
          sinon.assert.calledOnce(onDroppedMessage);
          assertIdle();
        });

        it("delivers the exit signals after the message", async () => {
          process.trapExit = true;
          const target = spawnWaiting(pauser);
          const linked = spawnWaiting(pauser);
          Scheduler.link(target, process);
          Scheduler.link(target, linked);

          Scheduler.exitSignal(ERTS.INIT_PID, target, reason, "exit");

          assert.strictEqual(linked.status, "exited");
          assert.deepStrictEqual(linked.exitReason, reason);

          await nextMacrotask();
          sinon.assert.calledOnce(onDroppedMessage);
        });
      });
    });

    describe("an exit signal between turns", () => {
      it("ends the process and the linked ones", () => {
        const linked = spawnLinked();

        Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

        assertEnded("exited", reason);
        assert.strictEqual(linked.exitReason, reason);
      });

      it("is dropped as a message when the process traps exits", () => {
        process.trapExit = true;

        Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

        assertIdle();
        assert.strictEqual(process.mailbox.length, 0);
      });
    });

    describe("stopResident()", () => {
      it("ends an idle process, and gives the reason to links and monitors", () => {
        const linked = spawnLinked({trapExit: true});
        const ref = ERTS.uniqueReference();
        Scheduler.monitor(
          linked,
          process,
          ref,
          Type.atom("process"),
          process.pid,
        );

        Scheduler.stopResident(process, reason);

        assertEnded("exited", reason);

        assert.deepStrictEqual(linked.mailbox.toArray(), [
          Type.tuple([Type.atom("EXIT"), process.pid, reason]),
          Type.tuple([
            Type.atom("DOWN"),
            ref,
            Type.atom("process"),
            process.pid,
            reason,
          ]),
        ]);
      });

      it("ends an idle process that traps exits", () => {
        process.trapExit = true;

        Scheduler.stopResident(process, reason);

        assertEnded("exited", reason);
      });

      it("ends a process in a turn once the turn is over, with the first reason", async () => {
        process.trapExit = true;
        const linked = spawnLinked({trapExit: true});
        const promise = Scheduler.runIn(process, pausing, []);

        Scheduler.stopResident(process, reason);
        Scheduler.stopResident(process, Type.atom("other"));

        assert.strictEqual(process.status, "waiting");
        assert.strictEqual(linked.mailbox.length, 0);

        Scheduler.resume(process, [123]);

        assert.strictEqual(await promise, 123);
        assertEnded("exited", reason);

        assert.deepStrictEqual(linked.mailbox.toArray(), [
          Type.tuple([Type.atom("EXIT"), process.pid, reason]),
        ]);
      });

      it("returns the result of a turn that it's called in", () => {
        const result = Scheduler.runIn(process, () => {
          Scheduler.stopResident(process, reason);
          return 123;
        }, []);

        assert.strictEqual(result, 123);
        assertEnded("exited", reason);
      });

      it("lets the promise resolve when it's called between the turn's end and the microtask", async () => {
        const promise = Scheduler.runIn(process, pausing, []);
        Scheduler.resume(process, [123]);
        Scheduler.run();

        Scheduler.stopResident(process, reason);

        assert.strictEqual(await promise, 123);
        assertEnded("exited", reason);
      });

      it("lets a turn that waits for the end of a suspend run first", async () => {
        const suspender = spawnWaiting(pauser);
        Scheduler.suspend(suspender, process);
        const promise = Scheduler.runIn(process, () => 123, []);

        Scheduler.stopResident(process, reason);
        assert.strictEqual(process.status, "runnable");
        Scheduler.unsuspend(suspender, process);

        assert.strictEqual(await promise, 123);
        assertEnded("exited", reason);
      });

      it("lets the turn end first when it's called in switchOut", () => {
        const result = Scheduler.runIn(process, () => 123, [], {
          switchOut: () => Scheduler.stopResident(process, reason),
        });

        assert.strictEqual(result, 123);
        assertEnded("exited", reason);
      });

      it("keeps the exit reason of a turn that fails", () => {
        assert.throws(() =>
          Scheduler.runIn(process, () => {
            Scheduler.stopResident(process, reason);
            throw new HologramBoxedError(normal, Type.atom("exit"));
          }, []),
        );

        assertEnded("failed", normal);
      });

      it("does nothing for a process that has ended", () => {
        Scheduler.stopResident(process, reason);
        Scheduler.stopResident(process, Type.atom("other"));

        assertEnded("exited", reason);
      });

      it("logs the exit signal to the root process, which can't end", () => {
        Scheduler.link(process, Scheduler.current());

        Scheduler.stopResident(process, reason);

        assertEnded("exited", reason);
        sinon.assert.calledOnce(consoleErrorStub);
        assert.include(
          consoleErrorStub.firstCall.args[0],
          "can't end, so it ignored an exit signal from",
        );
      });

      it("ends the running process when it's linked to the stopped one", () => {
        const after = sinon.spy();

        const error = thrownBy(() =>
          Scheduler.start(() => {
            Scheduler.link(Scheduler.current(), process);
            Scheduler.stopResident(process, reason);
            after();
          }, []),
        );

        assertExit(error, reason);
        assertEnded("exited", reason);
        sinon.assert.notCalled(after);
      });
    });
  });

  describe("holdResidents()", () => {
    const message = Type.atom("my_message");
    const origin = {epoch: 1, actorKeyChanges: 0};
    const reason = Type.atom("my_reason");

    let going, held;

    beforeEach(() => {
      going = Scheduler.createResident(sinon.spy());
      held = Scheduler.createResident(sinon.spy());
    });

    // Starts a process that works for a page, and runs it until it waits, unless the block returns.
    function spawnForPage(entry = receiver(() => true)) {
      const process = Scheduler.withOrigin(origin, () =>
        Scheduler.spawn(entry, []),
      );

      Scheduler.run();

      return process;
    }

    // Like spawnForPage(), with a link to the given process.
    function spawnLinkedTo(other, entry) {
      const process = spawnForPage(entry);
      Scheduler.link(other, process);

      return process;
    }

    // Starts a process that traps exits, linked to the given process, which counts as its parent.
    function spawnTrappingChild(parent) {
      const process = spawnLinkedTo(parent);
      process.trapExit = true;
      process.parent = parent.pid;

      return process;
    }

    // Runs the function in a turn of the resident process.
    function runTurn(resident, fun) {
      return Scheduler.runIn(resident, fun, [], {origin});
    }

    function assertPaused(...processes) {
      for (const process of processes) {
        assert.isTrue(process.isPaused);
      }
    }

    function assertGoing(...processes) {
      for (const process of processes) {
        assert.isFalse(process.isPaused);
      }
    }

    describe("a paused process", () => {
      it("gets a message sent to it only once it goes on", async () => {
        const process = spawnLinkedTo(held);

        Scheduler.holdResidents([held]);
        Scheduler.send(process.pid, message);
        await nextMacrotask();

        assert.strictEqual(process.status, "runnable");
        assert.deepStrictEqual(process.mailbox.toArray(), [message]);

        Scheduler.holdResidents([]);
        await nextMacrotask();

        assert.strictEqual(process.status, "done");
        assert.strictEqual(process.result, message);
      });

      it("keeps waiting once it goes on when nothing woke it", () => {
        const process = spawnLinkedTo(held);

        Scheduler.holdResidents([held]);
        Scheduler.holdResidents([]);
        Scheduler.run();

        assert.strictEqual(process.status, "waiting");
      });

      it("doesn't run when it was queued already", () => {
        const process = spawnLinkedTo(held, pauser);
        Scheduler.resume(process, [123]);

        Scheduler.holdResidents([held]);
        Scheduler.run();
        assert.strictEqual(process.status, "runnable");

        Scheduler.holdResidents([]);
        Scheduler.run();
        assert.strictEqual(process.result, 123);
      });

      it("goes on with the value of a promise that settled meanwhile", async () => {
        const deferred = buildDeferred();

        const process = spawnLinkedTo(held, (stack) =>
          Scheduler.awaitPromise(deferred.promise, stack.pop()),
        );

        Scheduler.holdResidents([held]);
        deferred.resolve("my value");
        await nextMacrotask();
        assert.strictEqual(process.status, "runnable");

        Scheduler.holdResidents([]);
        await nextMacrotask();
        assert.deepStrictEqual(process.result, Type.bitstring("my value"));
      });

      it("ends at once by an exit signal", () => {
        const process = spawnLinkedTo(held);
        Scheduler.holdResidents([held]);

        Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

        assert.strictEqual(process.status, "exited");
        assert.strictEqual(process.exitReason, reason);
        assertGoing(process);
        assert.strictEqual(held.exitReason, reason);

        // Nothing is left of them to let go on.
        Scheduler.holdResidents([]);
        assert.strictEqual(process.status, "exited");
      });

      it("goes on only once it's neither suspended nor paused, whichever came first", () => {
        const root = Scheduler.current();
        const suspend = (process) => Scheduler.suspend(root, process);
        const unsuspend = (process) => Scheduler.unsuspend(root, process);
        const hold = () => Scheduler.holdResidents([held]);
        const letGo = () => Scheduler.holdResidents([]);

        for (const [first, second, undoFirst, undoSecond] of [
          [suspend, hold, unsuspend, letGo],
          [suspend, hold, letGo, unsuspend],
          [hold, suspend, letGo, unsuspend],
          [hold, suspend, unsuspend, letGo],
        ]) {
          const process = spawnLinkedTo(held);

          first(process);
          second(process);
          Scheduler.send(process.pid, message);
          undoFirst(process);
          Scheduler.run();
          assert.strictEqual(process.status, "runnable");

          undoSecond(process);
          Scheduler.run();
          assert.strictEqual(process.result, message);
        }
      });

      describe("timers", () => {
        let clock;

        beforeEach(() => {
          clock = sinon.useFakeTimers({
            toFake: ["setTimeout", "clearTimeout", "performance"],
          });
        });

        afterEach(() => {
          Scheduler.reset();
          clock.restore();
        });

        // A receive with timeout 100 that takes no message.
        function sleeper() {
          return Scheduler.waitForMessage(sleeper, 100, (stack) => {
            Scheduler.resetReceive();
            return stack.pop();
          });
        }

        function assertEndsAfterRest(process) {
          clock.tick(39);
          Scheduler.run();
          assert.strictEqual(process.status, "waiting");

          clock.tick(2);
          Scheduler.run();
          assert.strictEqual(process.status, "done");
        }

        it("keep the time left of a receive", () => {
          const process = spawnLinkedTo(held, sleeper);
          clock.tick(60);

          Scheduler.holdResidents([held]);
          assert.strictEqual(clock.countTimers(), 0);
          clock.tick(1_000);

          Scheduler.holdResidents([]);
          assertEndsAfterRest(process);
        });

        it("stop and go on at one time for all the processes", () => {
          const timers = [1, 2].map(
            () => spawnLinkedTo(held, sleeper).receiveTimer,
          );

          const pauses = timers.map((timer) => sinon.spy(timer, "pause"));
          const resumes = timers.map((timer) => sinon.spy(timer, "resume"));
          const realNow = performance.now;
          let now = 50;
          performance.now = () => now++;

          try {
            Scheduler.holdResidents([held]);
            Scheduler.holdResidents([]);
          } finally {
            performance.now = realNow;
          }

          for (const [first, second] of [pauses, resumes]) {
            sinon.assert.calledOnce(first);
            sinon.assert.calledOnce(second);
            assert.isNumber(first.args[0][0]);
            assert.strictEqual(first.args[0][0], second.args[0][0]);
          }
        });

        it("keep the time left of a message timer", () => {
          const process = spawnLinkedTo(held);
          const ref = ERTS.uniqueReference();
          Scheduler.startTimer(ref, process.pid, message, 100);
          clock.tick(60);

          Scheduler.holdResidents([held]);
          clock.tick(1_000);
          assert.strictEqual(Scheduler.readTimer(ref), 40);

          Scheduler.holdResidents([]);
          assertEndsAfterRest(process);
        });

        it("start with the full time when set meanwhile", () => {
          const process = spawnLinkedTo(held);
          Scheduler.holdResidents([held]);

          Scheduler.startTimer(
            ERTS.uniqueReference(),
            process.pid,
            message,
            performance.now() + 40,
          );

          clock.tick(1_000);
          assert.strictEqual(process.status, "waiting");

          Scheduler.holdResidents([]);
          assertEndsAfterRest(process);
        });

        it("stand still until both a suspend and the pause are over", () => {
          const root = Scheduler.current();
          const process = spawnLinkedTo(held, sleeper);
          clock.tick(60);

          Scheduler.suspend(root, process);
          clock.tick(1_000);
          Scheduler.holdResidents([held]);
          Scheduler.unsuspend(root, process);
          clock.tick(1_000);
          Scheduler.suspend(root, process);
          Scheduler.holdResidents([]);
          clock.tick(1_000);
          assert.strictEqual(process.status, "waiting");

          Scheduler.unsuspend(root, process);
          assertEndsAfterRest(process);
        });
      });
    });

    describe("who is paused", () => {
      it("the held resident, whose next turn waits", async () => {
        Scheduler.holdResidents([held]);
        assertPaused(held);

        const promise = Scheduler.runIn(held, () => 123, []);
        await nextMacrotask();
        assert.strictEqual(held.status, "runnable");

        Scheduler.holdResidents([]);
        assert.strictEqual(await promise, 123);
      });

      it("everything linked through processes that don't trap exits, whoever spawned them", () => {
        const process1 = spawnLinkedTo(held);
        const process2 = spawnLinkedTo(process1);

        Scheduler.holdResidents([held]);

        assertPaused(process1, process2);
      });

      it("the whole tree of a child of the resident that traps exits", () => {
        const supervisor = spawnTrappingChild(held);
        const innerSupervisor = spawnTrappingChild(supervisor);
        const worker = spawnLinkedTo(innerSupervisor);

        Scheduler.holdResidents([held]);

        assertPaused(supervisor, innerSupervisor, worker);
      });

      it("a child started by the code of the resident", () => {
        const fun = syncFunFixture([], () => Type.nil());

        const pid = runTurn(held, () =>
          Scheduler.spawnDescribed(
            {type: "fun", fun},
            {link: {isPriority: false}},
          ),
        );

        const process = Scheduler.lookup(pid);
        Scheduler.setTrapExit(process, true);

        assert.strictEqual(process.parent, held.pid);

        Scheduler.holdResidents([held]);

        assertPaused(process);
      });

      it("not a process that traps exits and has another parent, or what is behind it", () => {
        const task = spawnLinkedTo(held);
        const supervisor = spawnForPage();
        supervisor.trapExit = true;
        Scheduler.link(supervisor, task);
        const otherTask = spawnLinkedTo(supervisor);

        Scheduler.holdResidents([held]);

        assertPaused(task);
        assertGoing(supervisor, otherTask);
      });

      it("not what is linked only to another resident", () => {
        Scheduler.link(held, going);
        const process = spawnLinkedTo(going);

        Scheduler.holdResidents([held]);

        assertGoing(going, process);
      });

      it("not the root process, an output device or a process that works for no page", () => {
        const root = Scheduler.current();
        const device = Scheduler.lookup(StandardDevices.userPid);

        const server = spawnWaiting(pauser);
        assert.isNull(server.origin);

        const behindServer = spawnLinkedTo(server);

        for (const process of [root, device, server]) {
          Scheduler.link(held, process);
        }

        Scheduler.holdResidents([held]);

        assertPaused(held);
        assertGoing(root, device, server, behindServer);
      });

      describe("is told by the page a process works for, not by the origin that a callback gives it", () => {
        // Starts a process with the origin. It links itself to the held resident, calls the function in a callback
        // with the other origin, and waits.
        const spawnCalling = (ownOrigin, callbackOrigin, fun, trapExit) => {
          const process = Scheduler.withOrigin(ownOrigin, () =>
            Scheduler.spawn(() => {
              const current = Scheduler.current();
              Scheduler.link(current, held);
              Scheduler.withOrigin(callbackOrigin, () => fun(current));

              return pauser();
            }, []),
          );

          process.trapExit = trapExit;
          Scheduler.run();
          assert.strictEqual(process.status, "waiting");

          return process;
        };

        it("when the callback makes a link", () => {
          const linked = spawnLinkedTo(held);
          Scheduler.holdResidents([held]);

          const link = (process) => {
            Scheduler.unlink(process, held);
            Scheduler.link(process, linked);
          };

          assertPaused(spawnCalling(origin, null, link, false));
          assertGoing(spawnCalling(null, origin, link, false));
        });

        for (const isTrapping of [true, false]) {
          it(`when the callback sets trap_exit to ${isTrapping}`, () => {
            Scheduler.holdResidents([held]);

            const setTrapExit = (process) =>
              Scheduler.setTrapExit(process, isTrapping);

            const process = spawnCalling(
              origin,
              null,
              setTrapExit,
              !isTrapping,
            );

            const other = spawnCalling(null, origin, setTrapExit, !isTrapping);

            assert.strictEqual(process.isPaused, !isTrapping);
            assertGoing(other);
          });
        }

        it("when start() is given the origin", () => {
          const [withPage, withoutPage] = [origin, null].map((given) => {
            let process;

            Scheduler.start(
              () => {
                process = Scheduler.current();
              },
              [],
              {origin: given},
            );

            return process;
          });

          assert.isTrue(withPage.worksForPage);
          assert.isFalse(withoutPage.worksForPage);
        });
      });

      it("not one of them that is linked later", () => {
        const root = Scheduler.current();
        const device = Scheduler.lookup(StandardDevices.userPid);
        const server = spawnWaiting(pauser);
        const behindServer = spawnLinkedTo(server);
        Scheduler.holdResidents([held]);

        for (const process of [root, device, server]) {
          Scheduler.link(held, process);
          Scheduler.link(process, held);
        }

        Scheduler.run();

        assertPaused(held);
        assertGoing(root, device, server, behindServer);
      });

      it("not a process without a link", () => {
        const process = spawnForPage();

        Scheduler.holdResidents([held]);
        Scheduler.send(process.pid, message);
        Scheduler.run();

        assert.strictEqual(process.result, message);
      });

      it("not a process linked to a going resident too", () => {
        const process = spawnLinkedTo(held);
        const shared = spawnLinkedTo(process);
        Scheduler.link(going, shared);
        const behindShared = spawnLinkedTo(shared);

        Scheduler.holdResidents([held]);

        // The links go both ways.
        assertGoing(process, shared, behindShared);
        assertPaused(held);

        Scheduler.holdResidents([held, going]);
        assertPaused(held, going, process, shared, behindShared);
      });

      it("only what the residents of the last call hold", () => {
        const process1 = spawnLinkedTo(held);
        const process2 = spawnLinkedTo(going);

        Scheduler.holdResidents([held]);
        Scheduler.holdResidents([going]);

        assertGoing(held, process1);
        assertPaused(going, process2);
      });

      it("nothing for a resident that has ended", async () => {
        Scheduler.stopResident(held, reason);
        Scheduler.holdResidents([held]);
        assertGoing(held);

        // Also when it ends while it's held.
        const process = spawnLinkedTo(going);
        const resident = Scheduler.createResident(sinon.spy());
        Scheduler.holdResidents([going, resident]);
        Scheduler.stopResident(resident, reason);
        Scheduler.unlink(going, process);
        await nextMacrotask();

        assertPaused(going);
        assertGoing(process, resident);
      });
    });

    describe("a change while a resident is held", () => {
      it("pauses a process that is linked later, and lets it go on when it's unlinked", async () => {
        const process = spawnForPage();
        Scheduler.holdResidents([held]);

        Scheduler.link(process, held);
        await nextMacrotask();
        assertPaused(process);

        Scheduler.unlink(process, held);
        await nextMacrotask();
        assertGoing(process);
      });

      it("counts when a turn of a resident makes it, with nothing queued", () => {
        const process = spawnLinkedTo(held);
        Scheduler.holdResidents([held]);
        assertPaused(process);

        runTurn(going, () => Scheduler.link(going, process));
        assertGoing(process);

        runTurn(going, () => Scheduler.unlink(going, process));
        assertPaused(process);
      });

      it("lets a process go on when the one between it and the resident ends", async () => {
        const between = spawnLinkedTo(held);
        const process = spawnTrappingChild(between);
        held.trapExit = true;
        Scheduler.holdResidents([held]);
        assertPaused(between, process);

        Scheduler.exitSignal(ERTS.INIT_PID, between, reason, "exit");
        assert.strictEqual(between.exitReason, reason);
        await nextMacrotask();

        assertPaused(held);
        assertGoing(process);

        // It took the EXIT message.
        assert.strictEqual(process.status, "done");
      });

      it("pauses a process once the going resident linked to it ends", async () => {
        const process = spawnTrappingChild(held);
        const link = spawnLinkedTo(process);
        Scheduler.link(going, link);
        Scheduler.holdResidents([held]);
        assertPaused(process);
        assertGoing(link);

        // The reason normal leaves the linked one alive.
        Scheduler.stopResident(going, Type.atom("normal"));
        await nextMacrotask();

        assertPaused(process, link);
      });

      it("counts for a link cut away from every process reached from the held resident", async () => {
        const process = spawnLinkedTo(held);

        // Reaches the process, but isn't reached from it.
        const supervisor = spawnForPage();
        supervisor.trapExit = true;
        Scheduler.link(supervisor, process);

        // Reaches the supervisor, its parent.
        const parent = spawnForPage();
        parent.trapExit = true;
        parent.parent = going.pid;
        supervisor.parent = parent.pid;
        Scheduler.link(parent, supervisor);
        Scheduler.link(going, parent);

        Scheduler.holdResidents([held]);
        assertGoing(process, supervisor, parent);

        Scheduler.unlink(parent, supervisor);
        await nextMacrotask();

        assertPaused(process);
        assertGoing(supervisor, parent);
      });

      it("counts for the trap_exit flag", async () => {
        const process = spawnLinkedTo(held);
        Scheduler.holdResidents([held]);

        Scheduler.setTrapExit(process, true);
        await nextMacrotask();
        assertGoing(process);

        Scheduler.setTrapExit(process, false);
        await nextMacrotask();
        assertPaused(process);
      });

      it("pauses the running process only once it's switched out", () => {
        const seen = [];

        const process = Scheduler.withOrigin(origin, () =>
          Scheduler.spawn(() => {
            Scheduler.link(state.process, held);
            seen.push(state.process.isPaused);

            return Scheduler.pause(identity);
          }, []),
        );

        Scheduler.holdResidents([held]);
        Scheduler.run();

        assert.deepStrictEqual(seen, [false]);
        assert.strictEqual(process.status, "waiting");
        assertPaused(process);
      });

      it("waits for the switch-out when it's called inside the loop", () => {
        const seen = [];
        const process = spawnLinkedTo(held);

        const caller = spawnLinkedTo(held, () => {
          Scheduler.holdResidents([held]);
          seen.push(process.isPaused, state.process.isPaused);

          return Scheduler.pause(identity);
        });

        // The caller wasn't linked yet when it ran.
        assert.deepStrictEqual(seen, [false, false]);
        assertPaused(held, process);

        Scheduler.run();
        assertPaused(caller);
      });

      it("keeps a queued process of the same run from running", () => {
        const process = spawnLinkedTo(held);

        Scheduler.spawn((stack) => {
          Scheduler.send(process.pid, message);
          Scheduler.holdResidents([held]);
          return stack.pop();
        }, []);

        Scheduler.run();
        assert.strictEqual(process.status, "runnable");
        assertPaused(process);
      });

      for (const [maker, link] of [
        ["the resident", (process) => Scheduler.link(going, process)],
        ["the process", (process) => Scheduler.link(process, going)],
      ]) {
        it(`counts for a link to a process that was linked to a held resident's process meanwhile, made by ${maker}`, async () => {
          const process = spawnLinkedTo(held);
          const parent = spawnForPage();

          // Reaches the process, but isn't reached from it.
          const supervisor = spawnForPage();
          supervisor.trapExit = true;
          supervisor.parent = parent.pid;
          Scheduler.link(supervisor, process);

          Scheduler.holdResidents([held]);
          Scheduler.link(parent, supervisor);
          await nextMacrotask();
          assertPaused(process);

          link(parent);
          await nextMacrotask();
          assertGoing(process);
        });
      }

      it("counts for a going resident made after the hold", () => {
        const before = spawnLinkedTo(going);
        Scheduler.link(held, before);
        Scheduler.holdResidents([held]);
        assertGoing(before);

        const newResident = Scheduler.createResident(sinon.spy());
        const after = spawnLinkedTo(newResident);
        Scheduler.link(held, after);
        Scheduler.run();
        assertGoing(after);
      });
    });

    describe("the end of a held resident", () => {
      it("ends the paused processes that don't trap exits", () => {
        const process = spawnLinkedTo(held);
        Scheduler.holdResidents([held]);

        Scheduler.stopResident(held, reason);

        assert.strictEqual(held.exitReason, reason);
        assert.strictEqual(process.exitReason, reason);
      });

      it("lets a child that traps exits stop its own children", async () => {
        const worker = spawnForPage();

        // Like a supervisor: ends with the reason of its parent's exit.
        const supervisor = spawnLinkedTo(held, (stack) => {
          stack.push(() => {
            throw new HologramBoxedError(reason, Type.atom("exit"));
          });

          return receiver(() => true);
        });

        supervisor.trapExit = true;
        supervisor.parent = held.pid;
        Scheduler.link(supervisor, worker);

        Scheduler.holdResidents([held]);
        assertPaused(supervisor, worker);

        Scheduler.stopResident(held, reason);
        assert.isNull(supervisor.exitReason);
        await nextMacrotask();

        assert.strictEqual(supervisor.exitReason, reason);
        assert.strictEqual(worker.exitReason, reason);
      });
    });

    describe("the walk", () => {
      const BIG = 130;

      let clock, lag, realNow, walkTime, walks;

      beforeEach(() => {
        clock = sinon.useFakeTimers({
          toFake: ["setTimeout", "clearTimeout", "performance"],
        });

        // Time that passes without a timeout.
        lag = 0;
        realNow = performance.now;
        performance.now = () => realNow.call(performance) + lag;
      });

      afterEach(() => {
        Scheduler.reset();
        performance.now = realNow;
        clock.restore();
      });

      // Links as many processes to the held resident as a walk needs for a rest after it, holds the resident,
      // and has each walk take the time, in milliseconds.
      function holdBig(time, count = BIG) {
        const linked = Array.from({length: count}, () =>
          spawnLinkedTo(held, pauser),
        );

        walkTime = time;
        const {links} = held;
        const values = links.values.bind(links);

        walks = sinon.stub(links, "values").callsFake(() => {
          lag += walkTime;
          return values();
        });

        Scheduler.holdResidents([held]);
        assertWalks(1);

        return linked;
      }

      function assertWalks(count) {
        assert.strictEqual(walks.callCount, count);
      }

      it("is followed by a rest of 10 times as long when it's a big one", () => {
        const process = spawnForPage();
        holdBig(3);

        Scheduler.link(held, process);
        Scheduler.run();
        clock.tick(29);
        Scheduler.run();
        assertGoing(process);
        assertWalks(1);

        // No loop runs.
        clock.tick(1);
        assertPaused(process);
        assertWalks(2);
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("is followed by a rest of at most 100 ms", () => {
        const process = spawnForPage();
        holdBig(50);

        Scheduler.link(held, process);
        Scheduler.run();
        clock.tick(99);
        assertGoing(process);

        clock.tick(1);
        assertPaused(process);
      });

      it("is followed by no rest when it's a small one", () => {
        const process = spawnForPage();
        holdBig(50, 10);

        Scheduler.link(held, process);
        Scheduler.run();
        assertPaused(process);
        assertWalks(2);

        Scheduler.unlink(held, process);
        Scheduler.run();
        assertGoing(process);
        assertWalks(3);
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("is a big one too when there are many held residents without a link", () => {
        const process = spawnForPage();
        holdBig(3, 1);

        const residents = Array.from({length: 2 * BIG}, () =>
          Scheduler.createResident(sinon.spy()),
        );

        Scheduler.holdResidents([held, ...residents]);
        Scheduler.link(held, process);
        Scheduler.run();
        assertGoing(process);

        clock.tick(30);
        assertPaused(process);
      });

      it("covers all the changes made in the rest at once", () => {
        const [linked] = holdBig(3);

        const processes = [1, 2, 3].map(() => {
          const process = spawnForPage();
          Scheduler.link(held, process);
          Scheduler.run();

          return process;
        });

        Scheduler.unlink(held, linked);
        Scheduler.unlink(held, processes[0]);
        Scheduler.run();
        assertPaused(linked);
        assertWalks(1);
        assert.strictEqual(clock.countTimers(), 1);

        clock.tick(30);
        assertGoing(linked, processes[0]);
        assertPaused(processes[1], processes[2]);
        assertWalks(2);

        clock.tick(1_000);
        assertWalks(2);
      });

      it("has a process go on with its messages when the rest ends with no loop running", async () => {
        const process = spawnLinkedTo(held);
        holdBig(3);
        Scheduler.send(process.pid, message);

        // The scheduled run() comes before what follows an await.
        Scheduler.unlink(held, process);
        await null;
        assert.strictEqual(process.status, "runnable");

        clock.tick(30);
        await null;
        assert.strictEqual(process.status, "done");
      });

      it("starts in the loop when the rest ends before its timeout came", () => {
        const process = spawnForPage();
        holdBig(3);
        Scheduler.link(held, process);
        Scheduler.run();
        assert.strictEqual(clock.countTimers(), 1);

        lag += 30;
        Scheduler.run();
        assertPaused(process);
        assertWalks(2);
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("starts in the timeout when that comes a little early", () => {
        const process = spawnForPage();
        holdBig(3);
        Scheduler.link(held, process);
        Scheduler.run();

        lag -= 1;
        clock.tick(30);
        assertPaused(process);
        assertWalks(2);
      });

      it("doesn't wait for the rest in holdResidents()", () => {
        const process1 = spawnForPage();
        const process2 = spawnLinkedTo(going);
        holdBig(3);
        Scheduler.link(held, process1);
        Scheduler.run();

        Scheduler.holdResidents([held, going]);
        assertPaused(process1, going, process2);
        assertWalks(2);
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("doesn't wait for the rest when holdResidents() is called in the loop", () => {
        const process = spawnLinkedTo(going);
        holdBig(3);

        Scheduler.spawn((stack) => {
          Scheduler.holdResidents([held, going]);
          return stack.pop();
        }, []);

        Scheduler.run();
        assertPaused(going, process);
        assertWalks(2);
      });

      it("isn't made when the residents are the same", () => {
        const process = spawnForPage();
        holdBig(3);

        Scheduler.holdResidents([held]);
        assertWalks(1);

        // Also in a rest with something to do after it.
        Scheduler.link(held, process);
        Scheduler.run();
        Scheduler.holdResidents([held]);
        assertWalks(1);

        clock.tick(30);
        assertPaused(process);
      });

      it("isn't made while nothing is held", () => {
        const process = spawnLinkedTo(held);

        const spies = [held, process].map(({links}) =>
          sinon.spy(links, "values"),
        );

        // So that no run is scheduled already.
        Scheduler.run();

        const queueMicrotaskSpy = sinon.spy(globalThis, "queueMicrotask");

        try {
          Scheduler.link(process, going);
          Scheduler.setTrapExit(process, true);
          Scheduler.unlink(process, going);
          sinon.assert.notCalled(queueMicrotaskSpy);
        } finally {
          queueMicrotaskSpy.restore();
        }

        Scheduler.run();
        spies.forEach((spy) => sinon.assert.notCalled(spy));
        assert.strictEqual(clock.countTimers(), 0);
      });

      it("isn't made for a process that works for no page", () => {
        holdBig(3, 1);
        const process = Scheduler.spawn(pauser, []);

        Scheduler.link(held, process);
        Scheduler.setTrapExit(process, true);
        Scheduler.unlink(held, process);
        Scheduler.run();

        assertWalks(1);
      });

      it("doesn't go over the links of a supervisor of the whole app or of a going resident", () => {
        const supervisor = spawnForPage(pauser);
        supervisor.trapExit = true;
        supervisor.parent = going.pid;
        Scheduler.link(going, supervisor);

        const process = spawnLinkedTo(supervisor);
        Scheduler.link(held, process);

        const spies = [going, supervisor].map(({links}) =>
          sinon.spy(links, "values"),
        );

        Scheduler.holdResidents([held]);

        assertPaused(held);
        assertGoing(supervisor, process);
        spies.forEach((spy) => sinon.assert.notCalled(spy));
      });

      describe("has no timeout left", () => {
        let process;

        beforeEach(() => {
          process = spawnForPage();
          holdBig(3);
          Scheduler.link(held, process);
          Scheduler.run();
          assert.strictEqual(clock.countTimers(), 1);
        });

        it("after reset()", () => {
          Scheduler.reset();
          assert.strictEqual(clock.countTimers(), 0);

          // No rest is left either.
          const resident = Scheduler.createResident(sinon.spy());
          const other = spawnForPage();
          Scheduler.holdResidents([resident]);
          Scheduler.link(resident, other);
          Scheduler.run();
          assertPaused(other);
        });

        it("when nothing is held any more", () => {
          Scheduler.holdResidents([]);
          assert.strictEqual(clock.countTimers(), 0);
          assertGoing(held, process);
        });

        it("when the last held resident has ended", () => {
          const other = spawnLinkedTo(held);
          Scheduler.holdResidents([held, going]);
          Scheduler.holdResidents([held]);
          assertPaused(other);
          Scheduler.setTrapExit(other, true);
          Scheduler.run();
          assert.strictEqual(clock.countTimers(), 1);

          Scheduler.stopResident(held, reason);
          Scheduler.run();
          assert.strictEqual(clock.countTimers(), 0);
          assertGoing(other);
        });

        it("when the last held resident has ended, which had no link", async () => {
          const unlinked = Scheduler.createResident(sinon.spy());
          const other = spawnLinkedTo(held);
          Scheduler.holdResidents([held, unlinked]);
          Scheduler.setTrapExit(other, true);
          Scheduler.stopResident(held, reason);
          Scheduler.run();
          assert.strictEqual(clock.countTimers(), 1);
          assertPaused(other);

          Scheduler.stopResident(unlinked, reason);
          await null;
          assert.strictEqual(clock.countTimers(), 0);
          assertGoing(other);
        });
      });
    });

    it("pauses the same processes as a simple model after random changes", () => {
      const clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      // Each look at the clock takes 1 ms, so a big walk has a rest after it.
      const realNow = performance.now;
      let lag = 0;
      performance.now = () => realNow.call(performance) + lag++;

      let seed = 1;

      const random = (count) => {
        seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648;
        return Math.floor(seed / 65_536) % count;
      };

      const pick = (list) => list[random(list.length)];
      const isAlive = (process) => process.exitReason === null;

      let bigResident, heldNow, processes, residents;
      const counts = {paused: 0, going: 0, turns: 0, late: 0};

      const spawnRandom = () => {
        const process = Scheduler.withOrigin(origin, () =>
          Scheduler.spawn(
            receiver(() => true),
            [],
          ),
        );

        process.trapExit = random(3) === 0;
        process.parent = pick([...residents, ...processes]).pid;
        processes.push(process);

        return process;
      };

      // Changes something, but doesn't end the process that runs.
      const change = () => {
        const current = Scheduler.current();
        const all = [...residents, ...processes].filter(isAlive);

        if (all.length === 0) {
          return;
        }

        const process1 = pick(all);
        const process2 = pick(all);
        const kind = random(20);

        if (kind < 8) {
          Scheduler.link(process1, process2);
        } else if (kind < 12) {
          // The links it has are what there is to take away.
          const links = [...(process1.links?.values() ?? [])];

          if (links.length > 0) {
            Scheduler.unlink(process1, Scheduler.lookup(pick(links).pid));
          }
        } else if (kind < 14) {
          Scheduler.setTrapExit(process1, !process1.trapExit);
        } else if (kind === 14) {
          Scheduler.send(process1.pid, message);
        } else if (kind === 15) {
          // Its exit signals can't be allowed to get to the process that runs.
          if (current.links === null || current.links.size === 0) {
            if (process1 !== current) {
              Scheduler.exitSignal(
                ERTS.INIT_PID,
                process1,
                Type.atom("kill"),
                "exit",
              );
            }
          }
        } else if (kind === 16) {
          heldNow = residents.filter(() => random(2) === 0);

          Scheduler.holdResidents(
            bigResident === null || heldNow.length === 0
              ? heldNow
              : [...heldNow, bigResident],
          );
        } else {
          Scheduler.link(process1, spawnRandom());
        }
      };

      // The processes that the end of one of the residents would take down, and the residents.
      const takenDown = (from) => {
        const taken = new Set(from.filter(isAlive));

        for (const process of taken) {
          for (const {pid} of process.links?.values() ?? []) {
            const other = Scheduler.lookup(pid);

            const isTaken = other.trapExit
              ? Interpreter.isStrictlyEqual(other.parent, process.pid)
              : true;

            if (isTaken && !residents.includes(other)) {
              taken.add(other);
            }
          }
        }

        return taken;
      };

      const countWrong = () => {
        const byHeld = takenDown(heldNow);

        const byGoing = takenDown(
          residents.filter((resident) => !heldNow.includes(resident)),
        );

        let wrong = 0;

        for (const process of [...residents, ...processes]) {
          const expected = byHeld.has(process) && !byGoing.has(process);
          wrong += process.isPaused === expected ? 0 : 1;
          counts[expected ? "paused" : "going"]++;
        }

        return wrong;
      };

      // Runs until nothing is left to do, also after a rest.
      const settle = () => {
        do {
          clock.tick(200);
          Scheduler.run();
        } while (clock.countTimers() > 0);
      };

      try {
        for (let round = 0; round < 60; round++) {
          const isBig = round % 2 === 1;
          Scheduler.reset();
          processes = [];

          // The dropped messages of the residents aren't what is tested.
          residents = [1, 2, 3, 4].map(() =>
            Scheduler.createResident(() => {}),
          );

          heldNow = [];
          bigResident = isBig ? Scheduler.createResident(() => {}) : null;

          for (let i = 0; isBig && i < 130; i++) {
            spawnLinkedTo(bigResident, pauser);
          }

          for (let step = 0; step < 30; step++) {
            const resident = pick(residents);

            if (
              random(3) === 0 &&
              resident.status === "idle" &&
              !resident.isPaused
            ) {
              counts.turns++;

              runTurn(resident, () => {
                for (let i = random(4); i >= 0; i--) {
                  change();
                  assert.isFalse(resident.isPaused);
                }

                return null;
              });
            } else {
              change();
            }

            Scheduler.run();

            // Without a big walk nothing is late.
            if (isBig) {
              counts.late += clock.countTimers();

              if (random(3) > 0) {
                continue;
              }

              settle();
            }

            assert.strictEqual(countWrong(), 0);
          }
        }
      } finally {
        Scheduler.reset();
        performance.now = realNow;
        clock.restore();
      }

      assert.isAbove(counts.paused, 500);
      assert.isAbove(counts.going, 500);
      assert.isAbove(counts.turns, 100);
      assert.isAbove(counts.late, 100);
    });

    it("is undone by reset()", async () => {
      const process = spawnLinkedTo(held);
      Scheduler.holdResidents([held]);
      Scheduler.unlink(held, process);

      Scheduler.reset();
      assertGoing(held, process);

      const newResident = Scheduler.createResident(sinon.spy());
      const newProcess = spawnLinkedTo(newResident);
      await nextMacrotask();

      assertGoing(held, process, newResident, newProcess);
    });
  });

  describe("isCallbackRunning()", () => {
    const origin = {epoch: 1, actorKeyChanges: 0};

    it("is false outside a callback, in the root process and in a spawned one", () => {
      const process = Scheduler.spawn(() => {
        x[0] = Scheduler.isCallbackRunning();
        return state.stack.pop();
      }, []);

      Scheduler.run();

      assert.isFalse(process.result);
      assert.isFalse(Scheduler.isCallbackRunning());
    });

    it("is true during a callback, also after a nested one, and false after it", () => {
      const isRunning = Scheduler.withOrigin(origin, () => {
        assert.isTrue(Scheduler.withOrigin(null, Scheduler.isCallbackRunning));
        return Scheduler.isCallbackRunning();
      });

      assert.isTrue(isRunning);
      assert.isFalse(Scheduler.isCallbackRunning());
    });

    it("is false after a callback that throws", () => {
      assert.throws(() =>
        Scheduler.withOrigin(origin, () => {
          throw new Error("my message");
        }),
      );

      assert.isFalse(Scheduler.isCallbackRunning());
    });

    it("is false in another process that runs during the callback", () => {
      const process = Scheduler.spawn(() => {
        x[0] = Scheduler.isCallbackRunning();
        return state.stack.pop();
      }, []);

      Scheduler.withOrigin(origin, () => Scheduler.run());

      assert.isFalse(process.result);
    });
  });

  describe("isLinkedToAny()", () => {
    it("tells whether holding the residents would pause the process", () => {
      const origin = {epoch: 1, actorKeyChanges: 0};
      const resident1 = Scheduler.createResident(sinon.spy());
      const resident2 = Scheduler.createResident(sinon.spy());

      const [linked, behindLinked, supervisor] = Scheduler.withOrigin(
        origin,
        () => [1, 2, 3].map(() => Scheduler.spawn(pauser, [])),
      );

      Scheduler.link(resident1, linked);
      Scheduler.link(linked, behindLinked);
      supervisor.trapExit = true;
      Scheduler.link(supervisor, linked);

      assert.isTrue(Scheduler.isLinkedToAny(linked, [resident2, resident1]));
      assert.isTrue(Scheduler.isLinkedToAny(behindLinked, [resident1]));
      assert.isFalse(Scheduler.isLinkedToAny(supervisor, [resident1]));
      assert.isFalse(Scheduler.isLinkedToAny(linked, [resident2]));
      assert.isFalse(Scheduler.isLinkedToAny(linked, []));
    });
  });

  describe("reset()", () => {
    it("drops the ETS tables", () => {
      const name = Type.atom("my_table");

      EtsTables.create({
        hasDecentralizedCounters: false,
        hasReadConcurrency: false,
        heir: null,
        isCompressed: false,
        isNamed: true,
        keypos: 1,
        name,
        protection: "protected",
        type: "set",
        writeConcurrency: false,
      });

      Scheduler.reset();

      assert.strictEqual(EtsTables.find(name, "read"), "id");
      assert.strictEqual(EtsTables.owned.size, 0);
    });

    it("frees the global names", () => {
      const name = Type.atom("my_name");
      GlobalNames.register(name, ERTS.INIT_PID);

      assert.strictEqual(GlobalNames.lookup(name), ERTS.INIT_PID);

      Scheduler.reset();

      assert.isNull(GlobalNames.lookup(name));
      assert.strictEqual(GlobalNames.byPid.size, 0);
    });

    it("frees the global locks", () => {
      const resource = Type.atom("my_resource");
      GlobalNames.lock(resource, Type.atom("my_requester_1"), ERTS.INIT_PID);

      const requester2 = Type.atom("my_requester_2");
      assert.isFalse(GlobalNames.isLockable(resource, requester2));

      Scheduler.reset();

      assert.isTrue(GlobalNames.isLockable(resource, requester2));
      assert.strictEqual(GlobalNames.locks.size, 0);
    });

    it("empties the run queue", () => {
      const process = Scheduler.spawn(identity, [1]);

      Scheduler.reset();
      Scheduler.run();

      assert.strictEqual(process.status, "runnable");
    });

    it("cancels a scheduled drain", async () => {
      const process = Scheduler.spawn(identity, [1]);

      Scheduler.reset();
      await nextMacrotask();

      assert.strictEqual(process.status, "runnable");
    });

    it("starts the PIDs over at 3", () => {
      Scheduler.spawn(identity, []);
      Scheduler.spawn(identity, []);

      Scheduler.reset();

      const process = Scheduler.spawn(identity, []);

      assert.deepStrictEqual(process.pid, clientPid(3));
    });

    it("empties the process table", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.run();
      Scheduler.reset();

      assert.isNull(Scheduler.lookup(process.pid));
    });

    it("drops the aliases", () => {
      const ref = ERTS.uniqueReference();
      const rootRef = ERTS.uniqueReference();

      Scheduler.alias(
        Scheduler.spawn(pauser, []),
        ref,
        "explicit_unalias",
        false,
      );
      Scheduler.alias(Scheduler.current(), rootRef, "reply", false);

      Scheduler.reset();

      assert.isNull(Scheduler.lookupAlias(ref));
      assert.isNull(Scheduler.lookupAlias(rootRef));
      assert.isNull(Scheduler.current().aliases);
    });

    it("frees the registered names", () => {
      const name = Type.atom("my_name");
      const rootName = Type.atom("my_root_name");

      Scheduler.register(name, Scheduler.spawn(pauser, []));
      Scheduler.register(rootName, Scheduler.current());

      Scheduler.reset();

      assert.isNull(Scheduler.lookupName(name));
      assert.isNull(Scheduler.lookupName(rootName));
      assert.deepStrictEqual(
        Scheduler.registeredNames(),
        StandardDevices.registeredNames(),
      );
      assert.isNull(Scheduler.current().registeredName);
    });

    it("lets an exit signal end a suspended process it dropped", () => {
      const suspender = Scheduler.spawn(pauser, []);
      const process = Scheduler.spawn(pauser, []);
      Scheduler.suspend(suspender, process);

      Scheduler.reset();

      const reason = Type.atom("my_reason");
      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.strictEqual(process.status, "exited");
      assert.strictEqual(process.exitReason, reason);
    });

    it("doesn't let a process it drops run once the one that suspends it ends", () => {
      const process = Scheduler.spawn(pauser, []);
      Scheduler.run();

      const suspender = Scheduler.spawn((stack) => {
        Scheduler.suspend(state.process, process);
        Scheduler.resume(process);
        Scheduler.reset();
        return stack.pop();
      }, []);

      Scheduler.run();
      Scheduler.run();

      assert.isNotNull(suspender.exitReason);
      assert.strictEqual(process.status, "runnable");
    });

    it("makes a new root process", () => {
      const root = Scheduler.current();

      Scheduler.reset();

      assert.notStrictEqual(Scheduler.current(), root);
      assert.strictEqual(Scheduler.current().pid, ERTS.INIT_PID);
    });

    it("lets run() run processes again when called during a call from JS", () => {
      let process = null;

      Scheduler.callEntry((stack) => {
        Scheduler.reset();
        process = Scheduler.spawn(identity, [1]);
        Scheduler.run();

        return stack.pop();
      }, []);

      assert.strictEqual(process.status, "done");
    });

    it("lets run() run processes again in the outer call when called during a nested one", () => {
      let process = null;

      Scheduler.callEntry((stack) => {
        Scheduler.callEntry((innerStack) => {
          Scheduler.reset();
          return innerStack.pop();
        }, []);

        assert.strictEqual(state.stack, stack);

        process = Scheduler.spawn(identity, [1]);
        Scheduler.run();

        return stack.pop();
      }, []);

      assert.strictEqual(process.status, "done");
      assert.isNull(state.stack);
    });

    it("empties the root process's stack", () => {
      Scheduler.current().stack.push(1);

      Scheduler.reset();

      assert.deepStrictEqual(Scheduler.current().stack, []);
    });

    it("empties the root process's dictionary", () => {
      ProcessDictionary.put(Type.atom("my_key"), Type.integer(1));

      Scheduler.reset();

      assert.deepStrictEqual(ProcessDictionary.entries(), []);
    });

    it("clears the registers, keeping the same array", () => {
      x[0] = 1;

      Scheduler.reset();

      assert.strictEqual(state.x, x);
      assert.strictEqual(x.length, 0);
    });
  });
});
