"use strict";

import {
  assert,
  assertBoxedError,
  buildCantWaitErrorMsg,
  defineRuntimeGlobals,
  sinon,
  syncFunFixture,
} from "../support/helpers.mjs";

import ActionLock from "../../../assets/js/action_lock.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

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

// Returns a block that throws the given error.
function buildThrower(error) {
  return () => {
    throw error;
  };
}

function clientPid(id, serial = 0) {
  return Type.pid(NodeTable.CLIENT_NODE, [id, serial, 0]);
}

// The messages in the process's mailbox that haven't been removed, oldest first.
function liveMessages(process) {
  return process.mailbox.slice(process.mailboxHead);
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

  describe("processes", () => {
    it("gives spawned processes PIDs made from a counter that starts at 1", () => {
      const process1 = Scheduler.spawn(identity, []);
      const process2 = Scheduler.spawn(identity, []);

      assert.deepStrictEqual(process1.pid, clientPid(1));
      assert.strictEqual(process1.id, 1);
      assert.deepStrictEqual(process2.pid, clientPid(2));
      assert.strictEqual(process2.id, 2);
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
      assert.deepStrictEqual(root.mailbox, []);
      assert.isNull(root.stack);
      assert.isNull(root.next);
      assert.isNull(root.frames);
      assert.strictEqual(Scheduler.current(), root);
    });

    it("lookup() finds a live spawned process", () => {
      Scheduler.spawn(identity, []);
      const process = Scheduler.spawn(identity, []);

      assert.strictEqual(Scheduler.lookup(clientPid(2)), process);
    });

    it("lookup() finds the root process", () => {
      assert.strictEqual(Scheduler.lookup(clientPid(0)), Scheduler.current());
    });

    it("lookup() gives null for a PID no process has had", () => {
      assert.isNull(Scheduler.lookup(clientPid(1)));
    });

    it("lookup() gives null for a PID of another node", () => {
      Scheduler.spawn(identity, []);

      assert.isNull(Scheduler.lookup(Type.pid("my_node@my_host", [1, 0, 0])));
    });

    it("lookup() gives null for a PID of another creation", () => {
      Scheduler.spawn(identity, []);

      assert.isNull(
        Scheduler.lookup(Type.pid(NodeTable.CLIENT_NODE, [1, 0, 1])),
      );
    });

    it("lookup() gives null for a PID with the id of a live process but another serial", () => {
      Scheduler.spawn(identity, []);

      assert.isNull(Scheduler.lookup(clientPid(1, 1)));
    });

    it("lookup() gives null for a PID whose id is past 28 bits", () => {
      assert.isNull(Scheduler.lookup(clientPid(2 ** 28)));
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
      it("gives the banner and the stacktrace of an error", () => {
        failWith(boxedError(Type.errorStruct("MyError", "my message")), {
          framed: true,
        });

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          `Process #PID<0.1.0> raised an exception\n** (MyError) my message\n${stacktraceText}`,
        );
      });

      it("gives the banner alone for an error without a stacktrace", () => {
        failWith(boxedError(Type.errorStruct("MyError", "my message")));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.1.0> raised an exception\n** (MyError) my message",
        );
      });

      it("gives the banner alone for a raised error with client stacktraces off", () => {
        globalThis.Hologram.config.stacktraces = false;
        failWith(raisedError);

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.1.0> raised an exception\n** (MyError) my message",
        );
      });

      it("gives a throw as a nocatch error with the stacktrace of the throw", () => {
        failWith(boxedError(Type.atom("t"), "throw"), {framed: true});

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          `Process #PID<0.1.0> raised an exception\n** (ErlangError) Erlang error: {:nocatch, :t}\n${stacktraceText}`,
        );
      });

      it("gives the banner alone for a throw without a stacktrace", () => {
        // A frame outside the process mustn't show in its report.
        CallStack.push(buildFrame("outside"));
        failWith(boxedError(Type.atom("t"), "throw"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "Process #PID<0.1.0> raised an exception\n** (ErlangError) Erlang error: {:nocatch, :t}",
        );
      });

      it("gives the name and the message of a JS error, and the error itself", () => {
        const process = failWith(() => new TypeError("my error"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.1.0> raised an exception\n** (TypeError) my error",
          process.error,
        );
      });

      it("gives the message of a JS error as it is when it has a format specifier", () => {
        const process = failWith(() => new Error("bad %s width"));

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.1.0> raised an exception\n** (Error) bad %s width",
          process.error,
        );
      });

      it("gives a thrown JS value that isn't an error", () => {
        failWith(() => "my value");

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.1.0> raised an exception\n** (throw) my value",
          "my value",
        );
      });

      it("gives a fixed text for a thrown JS value that can't be turned into a string", () => {
        const value = Object.create(null);
        failWith(() => value);

        sinon.assert.calledOnceWithExactly(
          consoleErrorStub,
          "%s",
          "Process #PID<0.1.0> raised an exception\n** (throw) unprintable JavaScript value",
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
          "Process #PID<0.1.0> raised an exception\n** (throw) unprintable JavaScript value",
        );
      });

      it("falls back to what the error says about itself when formatting it fails, and the loop goes on", () => {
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
          "Process #PID<0.1.0> raised an exception\n** (throw) :t",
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
          [[Type.encodeMapKey(process2.pid), process2.pid]],
        );

        assert.deepStrictEqual(
          [...process2.links],
          [[Type.encodeMapKey(process1.pid), process1.pid]],
        );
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
        assert.deepStrictEqual(liveMessages(linked), []);
      });

      it("a normal end sends a message to a linked process that traps exits", () => {
        const linked = spawnTrappingWaiter();

        const process = runLinked(identity, linked);

        assert.deepStrictEqual(liveMessages(linked), [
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
        assert.deepStrictEqual(liveMessages(linked), [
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

        assert.deepStrictEqual(liveMessages(linked), [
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

        assert.deepStrictEqual(liveMessages(process3), [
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
        assert.deepStrictEqual(liveMessages(process), []);
      });

      it("are a message for a process that traps exits, whatever the reason", () => {
        const process = spawnTrappingWaiter();

        exit(process, reason);
        exit(process, normal);

        const root = Scheduler.current();

        assert.deepStrictEqual(liveMessages(process), [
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

        assert.deepStrictEqual(liveMessages(process3), [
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
          messages = liveMessages(self);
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

        assert.deepStrictEqual(liveMessages(trapping), [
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
        assert.isArray(root.mailbox);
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

      it("with kill are logged and dropped, trapping exits or not", () => {
        const process1 = runInProcess(() => exit(root, kill));
        assertIgnoredExitLogged(process1, ":killed");

        consoleErrorStub.resetHistory();
        root.trapExit = true;

        const process2 = runInProcess(() => exit(root, kill));
        assertIgnoredExitLogged(process2, ":killed");

        assert.deepStrictEqual(liveMessages(root), []);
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

        assert.deepStrictEqual(liveMessages(root), [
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
        assert.deepStrictEqual(liveMessages(root), [reason]);
        assert.strictEqual(linked.status, "waiting");
      });

      it("from its own call with kill stop that call when it traps exits too", () => {
        root.trapExit = true;

        const error = processExitOf(() => exit(root, kill));

        assert.deepStrictEqual(error.reason, killed);
        assert.deepStrictEqual(liveMessages(root), []);
      });

      it("from its own call are messages when it traps exits", () => {
        root.trapExit = true;

        exit(root, reason);

        assert.deepStrictEqual(liveMessages(root), [exitMessage(root, reason)]);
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
      function monitor(owner, target) {
        const ref = ERTS.uniqueReference();
        Scheduler.monitor(owner, target, ref, Type.atom("process"), target.pid);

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
          type: Type.atom("process"),
          item: target.pid,
          key: Type.encodeMapKey(ref),
        });

        assert.strictEqual(owner.monitors.size, 1);
        assert.deepStrictEqual([...target.monitoredBy], [entry]);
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

          assert.deepStrictEqual(liveMessages(owner), [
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
        assert.deepStrictEqual(liveMessages(owner), [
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
        assert.deepStrictEqual(liveMessages(owner), [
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

        assert.deepStrictEqual(liveMessages(owner), [
          exitMessage(target, reason),
          downMessage(ref1, target, reason),
          downMessage(ref3, target, reason),
        ]);

        assert.deepStrictEqual(liveMessages(other), [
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
          [...target.monitoredBy].map((entry) => entry.owner),
          [other],
        );

        exit(target, reason);

        assert.deepStrictEqual(liveMessages(other), [
          downMessage(ref, target, reason),
        ]);
      });

      it("the root process gets DOWN like any other", () => {
        const root = Scheduler.current();
        const target = spawnWaiter();
        const ref = monitor(root, target);

        exit(target, reason);

        assert.deepStrictEqual(liveMessages(root), [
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

        assert.deepStrictEqual(liveMessages(owner), [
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

        assert.deepStrictEqual(liveMessages(owner), []);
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
    });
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

      assert.deepStrictEqual(liveMessages(process), [a, b, c]);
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

      assert.strictEqual(Scheduler.current().receiveIndex, 0);
      assert.strictEqual(Scheduler.peekMessage(), a);
    });

    it("removeMessage() at the first message removes it", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);

      Scheduler.removeMessage();

      assert.deepStrictEqual(liveMessages(Scheduler.current()), [b]);
      assert.strictEqual(Scheduler.peekMessage(), b);
    });

    it("removeMessage() past the first message removes it and moves the cursor back to the first message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);
      Scheduler.send(ERTS.INIT_PID, c);
      Scheduler.nextMessage();

      Scheduler.removeMessage();

      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a, c]);
      assert.strictEqual(Scheduler.current().receiveIndex, 0);
      assert.strictEqual(Scheduler.peekMessage(), a);
    });

    it("takeMessage() takes out the first matching message and returns true", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);
      Scheduler.send(ERTS.INIT_PID, b);

      assert.isTrue(
        Scheduler.takeMessage(Scheduler.current(), (message) => message === b),
      );
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a, b]);
    });

    it("takeMessage() takes out the first live message", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);

      assert.isTrue(
        Scheduler.takeMessage(Scheduler.current(), (message) => message === a),
      );
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [b]);
      assert.strictEqual(Scheduler.peekMessage(), b);
    });

    it("takeMessage() returns false and takes nothing out when no message matches", () => {
      Scheduler.send(ERTS.INIT_PID, a);

      assert.isFalse(
        Scheduler.takeMessage(Scheduler.current(), (message) => message === b),
      );
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a]);
    });

    it("takeMessage() moves a receive cursor that is past the message back with it", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(ERTS.INIT_PID, b);
      Scheduler.send(ERTS.INIT_PID, c);
      Scheduler.send(ERTS.INIT_PID, d);
      Scheduler.nextMessage();
      Scheduler.nextMessage();

      Scheduler.takeMessage(Scheduler.current(), (message) => message === b);

      assert.strictEqual(Scheduler.peekMessage(), c);

      Scheduler.takeMessage(Scheduler.current(), (message) => message === d);

      assert.strictEqual(Scheduler.peekMessage(), c);
    });

    it("receives a message sent after the mailbox was emptied", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.removeMessage();

      Scheduler.send(ERTS.INIT_PID, b);

      assert.strictEqual(Scheduler.peekMessage(), b);
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [b]);
    });

    it("keeps the mailbox in order past the compaction of removed first messages", () => {
      const root = Scheduler.current();

      for (let i = 0; i < 10; ++i) {
        Scheduler.send(ERTS.INIT_PID, Type.integer(i));
      }

      for (let i = 0; i < 100; ++i) {
        Scheduler.send(ERTS.INIT_PID, Type.integer(i + 10));

        assert.deepStrictEqual(Scheduler.peekMessage(), Type.integer(i));

        Scheduler.removeMessage();

        assert.isAtMost(root.mailbox.length, 22);
      }

      assert.deepStrictEqual(
        liveMessages(root),
        Array.from({length: 10}, (_, i) => Type.integer(i + 100)),
      );
    });

    it("receives selectively, leaving the other messages in order and the cursor at the first one", () => {
      let rest = null;
      let receiveIndex = null;

      function inspector() {
        const process = Scheduler.current();
        rest = liveMessages(process);
        receiveIndex = process.receiveIndex;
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
      assert.strictEqual(receiveIndex, 0);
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
      assert.deepStrictEqual(process.mailbox.slice(process.mailboxHead), [a]);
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

      Scheduler.send(Type.pid("my_node@my_host", [1, 0, 0]), a);

      assert.deepStrictEqual(liveMessages(process), []);
    });

    it("collects the messages sent to the root process in its mailbox", () => {
      Scheduler.send(ERTS.INIT_PID, a);
      Scheduler.send(clientPid(0), b);

      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a, b]);
    });

    it("waitForMessage() throws for the root process", () => {
      assert.throws(
        () => Scheduler.waitForMessage(identity),
        HologramInterpreterError,
        "the root process can't wait for a message",
      );

      assert.isFalse(Scheduler.current().waitingForMessage);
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
        messages = liveMessages(Scheduler.current());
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
      assert.throws(
        () => Scheduler.waitForMessage(identity, 1, timeoutBlock),
        HologramInterpreterError,
        "the root process can't wait for a message",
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
      assert.deepStrictEqual(liveMessages(process), []);

      clock.tick(2);
      assert.deepStrictEqual(liveMessages(process), [a]);

      clock.tick(1_000);
      assert.deepStrictEqual(liveMessages(process), [a]);
    });

    it("sends the message for a deadline in the past, but not before startTimer() returns", () => {
      clock.tick(100);
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 50);

      assert.deepStrictEqual(liveMessages(Scheduler.current()), []);
      assert.strictEqual(Scheduler.readTimer(ref), 0);

      clock.tick(1);
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a]);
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

      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a]);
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

    it("sends nothing when a timer for a name expires", () => {
      const sendSpy = sinon.spy(Scheduler, "send");
      Scheduler.startTimer(ref, name, a, 100);

      clock.tick(101);

      sinon.assert.notCalled(sendSpy);
      assert.isNull(Scheduler.readTimer(ref));
    });

    it("readTimer() gives the milliseconds left and keeps the timer running", () => {
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);
      assert.strictEqual(Scheduler.readTimer(ref), 100);

      clock.tick(30);
      assert.strictEqual(Scheduler.readTimer(copyRef(ref)), 70);

      clock.tick(71);
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a]);
    });

    it("cancelTimer() gives the milliseconds left and stops the timer", () => {
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 100);

      clock.tick(30);
      assert.strictEqual(Scheduler.cancelTimer(copyRef(ref)), 70);
      assert.strictEqual(clock.countTimers(), 0);

      assert.isNull(Scheduler.cancelTimer(ref));
      assert.isNull(Scheduler.readTimer(ref));

      clock.tick(1_000);
      assert.deepStrictEqual(liveMessages(Scheduler.current()), []);
    });

    it("cancelTimer() gives 0 and stops the timer when its deadline has passed but it hasn't expired yet", () => {
      clock.tick(100);
      Scheduler.startTimer(ref, ERTS.INIT_PID, a, 50);

      assert.strictEqual(Scheduler.cancelTimer(ref), 0);

      clock.tick(1_000);
      assert.deepStrictEqual(liveMessages(Scheduler.current()), []);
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
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [b]);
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
      assert.deepStrictEqual(liveMessages(Scheduler.current()), [a]);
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

    function assertEntry(result, registers) {
      assert.strictEqual(result, entry);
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

        it("gives null for a fun encoded from IR", () => {
          assertNoEntry(
            getEntry(
              syncFunFixture(["p"], () => a),
              [a],
            ),
          );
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
    });

    afterEach(() => {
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

        it("raises for a compiled fun that awaits a task, and the action keeps the lock", async () => {
          ActionLock.acquire();

          try {
            const fun = buildCompiledFun(1, [], () =>
              ActionLock.suspend(new Promise(() => {})),
            );

            assertBoxedError(
              () => Scheduler[caller](fun, [a]),
              "Hologram.MisuseError",
              buildCantWaitErrorMsg(
                "the anonymous function in :aaa_bbb.my_fun/0",
                "it was called from code that can't wait for it",
              ),
            );

            assert.deepStrictEqual(x, []);
            assert.deepStrictEqual(state.stack, ["saved", continuation]);

            // A stop at Task.await/1 takes effect in a microtask.
            await nextMacrotask();
            assert.isTrue(ActionLock.isHeld());
          } finally {
            ActionLock.reset();
          }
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
  });

  describe("reset()", () => {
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

    it("starts the PIDs over at 1", () => {
      Scheduler.spawn(identity, []);
      Scheduler.spawn(identity, []);

      Scheduler.reset();

      const process = Scheduler.spawn(identity, []);

      assert.deepStrictEqual(process.pid, clientPid(1));
    });

    it("empties the process table", () => {
      const process = Scheduler.spawn(pauser, []);

      Scheduler.run();
      Scheduler.reset();

      assert.isNull(Scheduler.lookup(process.pid));
    });

    it("makes a new root process", () => {
      const root = Scheduler.current();

      Scheduler.reset();

      assert.notStrictEqual(Scheduler.current(), root);
      assert.strictEqual(Scheduler.current().pid, ERTS.INIT_PID);
    });

    it("clears the registers, keeping the same array", () => {
      x[0] = 1;

      Scheduler.reset();

      assert.strictEqual(state.x, x);
      assert.strictEqual(x.length, 0);
    });
  });
});
