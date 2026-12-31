"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  assertPortOnceInTrace,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  raiseWithFrames,
  sinon,
} from "../support/helpers.mjs";

import Erlang_Global from "../../../assets/js/erlang/global.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const re_register_name = Erlang_Global["re_register_name/3"];
const register_name = Erlang_Global["register_name/3"];
const register_name_external = Erlang_Global["register_name_external/3"];
const registered_names = Erlang_Global["registered_names/0"];
const unregister_name = Erlang_Global["unregister_name/1"];
const whereis_name = Erlang_Global["whereis_name/1"];

const name1 = Type.atom("my_name_1");
const name2 = Type.atom("my_name_2");
const name3 = Type.atom("my_name_3");

const no = Type.atom("no");
const ok = Type.atom("ok");
const undefinedAtom = Type.atom("undefined");
const yes = Type.atom("yes");

const resolver = Type.tuple([Type.atom("my_module"), Type.atom("my_fun")]);

function funOfArity(arity) {
  return Type.functionCapture("MyModule", "my_fun", arity, []);
}

function setMultiNameAction(action) {
  ERTS.applicationEnv.put(
    Type.atom("kernel"),
    Type.atom("global_multi_name_action"),
    Type.atom(action),
  );
}

// Returns the PID of a new process, which stays alive.
function spawnWaiting() {
  const process = Scheduler.spawn(() => Scheduler.pause(null), []);

  Scheduler.run();
  assert.strictEqual(process.status, "waiting");

  return process.pid;
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/global_test.exs
// Always update both together.

describe("Erlang_Global", () => {
  let deadPid, log, originalLogger, pid1, pid2;

  beforeEach(() => {
    Scheduler.reset();
    ERTS.scheduler = Scheduler;

    pid1 = spawnWaiting();
    pid2 = spawnWaiting();
    deadPid = Scheduler.pidFor(123);

    // The unit tests have no compiled logger.
    log = sinon.spy(() => ok);
    originalLogger = globalThis.Erlang_Logger;
    globalThis.Erlang_Logger = {"log/3": log};
  });

  afterEach(() => {
    globalThis.Erlang_Logger = originalLogger;
    ERTS.applicationEnv.clear();

    Scheduler.reset();
    ERTS.scheduler = null;
  });

  // Tests for a function that takes a name, a PID and a resolver.
  function testArgs(functionName) {
    const fun = Erlang_Global[`${functionName}/3`];

    it("takes a fun with arity 3 as the resolver", () => {
      assertBoxedStrictEqual(fun(name1, pid1, funOfArity(3)), yes);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("raises FunctionClauseError if the second argument is not a PID", () => {
      const args = [name1, Type.atom("abc"), resolver];

      assertBoxedError(
        () => fun(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(`:global.${functionName}/3`, args),
      );
    });

    it("checks the PID before the resolver", () => {
      const args = [name1, Type.atom("abc"), Type.atom("xyz")];

      assertBoxedError(
        () => fun(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(`:global.${functionName}/3`, args),
      );
    });

    it("raises FunctionClauseError if the resolver is not a fun with arity 3 or a pair of atoms", () => {
      const invalidResolvers = [
        Type.atom("abc"),
        funOfArity(2),
        Type.tuple([Type.atom("my_module")]),
        Type.tuple([Type.atom("my_module"), Type.integer(1)]),
        Type.tuple([Type.integer(1), Type.atom("my_fun")]),
        Type.tuple([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
      ];

      for (const invalidResolver of invalidResolvers) {
        assertBoxedError(
          () => fun(name1, pid1, invalidResolver),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":global.allow_tuple_fun/1", [
            invalidResolver,
          ]),
        );
      }

      assertBoxedStrictEqual(whereis_name(name1), undefinedAtom);
    });

    it("is in the trace once when the PID is invalid", () => {
      assertPortOnceInTrace(
        "global",
        Erlang_Global,
        functionName,
        [name1, Type.atom("abc"), resolver],
        "_check_args",
        4,
      );
    });

    it("is in the trace under allow_tuple_fun/1 when the resolver is invalid", () => {
      const privatePort = Erlang_Global["_check_args/4"];

      // The ports wrapped the way a bundle registers them, so each pushes a frame of its own.
      const wrapPort = (name, arity, port) =>
        Interpreter.defineErlangFunction("global", name, arity, port, false);

      Erlang_Global["_check_args/4"] = wrapPort("_check_args", 4, privatePort);

      let error;

      try {
        error = raiseWithFrames(() =>
          wrapPort(functionName, 3, fun)(name1, pid1, Type.atom("abc")),
        );
      } finally {
        Erlang_Global["_check_args/4"] = privatePort;
      }

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => [frame.function, frame.arityOrArgs]),
        [
          ["allow_tuple_fun", Type.list([Type.atom("abc")])],
          [functionName, 3],
        ],
      );
    });
  }

  describe("re_register_name/3", () => {
    testArgs("re_register_name");

    it("free name", () => {
      assertBoxedStrictEqual(re_register_name(name1, pid1, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("takes the name from the process that has it", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(re_register_name(name1, pid2, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name1), pid2);
    });

    it("gives a process a second name, without a log", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(re_register_name(name2, pid1, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
      assertBoxedStrictEqual(whereis_name(name2), pid1);
      sinon.assert.notCalled(log);
    });

    it("dead process", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(re_register_name(name1, deadPid, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name1), undefinedAtom);
    });
  });

  describe("register_name/3", () => {
    testArgs("register_name");

    it("free name", () => {
      assertBoxedStrictEqual(register_name(name1, pid1, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("name that isn't an atom", () => {
      const name = Type.tuple([Type.bitstring("abc"), Type.integer(1)]);

      assertBoxedStrictEqual(register_name(name, pid1, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name), pid1);
    });

    it("name of another process", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(register_name(name1, pid2, resolver), no);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
      sinon.assert.notCalled(log);
    });

    it("name the process has already", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(register_name(name1, pid1, resolver), no);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
      sinon.assert.notCalled(log);
    });

    it("refuses a second name for a process, with a log of the new name and the ones it has", () => {
      register_name(name1, pid1, resolver);
      re_register_name(name2, pid1, resolver);

      assertBoxedStrictEqual(register_name(name3, pid1, resolver), no);
      assertBoxedStrictEqual(whereis_name(name3), undefinedAtom);

      sinon.assert.calledOnceWithExactly(
        log,
        Type.atom("error"),
        Type.charlist("global: ~w registered under several names: ~tw\n"),
        Type.list([pid1, Type.list([name3, name1, name2])]),
      );
    });

    it("gives a process a second name when global_multi_name_action is allow", () => {
      setMultiNameAction("allow");
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(register_name(name2, pid1, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
      assertBoxedStrictEqual(whereis_name(name2), pid1);
      sinon.assert.notCalled(log);
    });

    it("refuses a second name when global_multi_name_action has another value", () => {
      setMultiNameAction("abc");
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(register_name(name2, pid1, resolver), no);
      assertBoxedStrictEqual(whereis_name(name2), undefinedAtom);
      sinon.assert.calledOnce(log);
    });

    it("dead process", () => {
      assertBoxedStrictEqual(register_name(name1, deadPid, resolver), yes);
      assertBoxedStrictEqual(whereis_name(name1), undefinedAtom);
    });
  });

  describe("register_name_external/3", () => {
    it("free name", () => {
      assertBoxedStrictEqual(
        register_name_external(name1, pid1, resolver),
        yes,
      );
      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("name of another process", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(register_name_external(name1, pid2, resolver), no);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("name the process has already", () => {
      register_name_external(name1, pid1, resolver);

      assertBoxedStrictEqual(register_name_external(name1, pid1, resolver), no);
      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("gives a process a second name, without a log", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(
        register_name_external(name2, pid1, resolver),
        yes,
      );
      assertBoxedStrictEqual(whereis_name(name1), pid1);
      assertBoxedStrictEqual(whereis_name(name2), pid1);
      sinon.assert.notCalled(log);
    });

    it("its name counts when register_name/3 looks for the names of a process", () => {
      register_name_external(name1, pid1, resolver);

      assertBoxedStrictEqual(register_name(name2, pid1, resolver), no);
      assertBoxedStrictEqual(whereis_name(name2), undefinedAtom);

      sinon.assert.calledOnceWithExactly(
        log,
        Type.atom("error"),
        Type.charlist("global: ~w registered under several names: ~tw\n"),
        Type.list([pid1, Type.list([name2, name1])]),
      );
    });

    it("dead process", () => {
      assertBoxedStrictEqual(
        register_name_external(name1, deadPid, resolver),
        yes,
      );

      assertBoxedStrictEqual(whereis_name(name1), undefinedAtom);
    });

    it("takes any term as the resolver", () => {
      assertBoxedStrictEqual(
        register_name_external(name1, pid1, Type.atom("abc")),
        yes,
      );

      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("raises FunctionClauseError if the second argument is not a PID", () => {
      const args = [name1, Type.atom("abc"), resolver];

      assertBoxedError(
        () => register_name_external(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":global.register_name_external/3", args),
      );
    });
  });

  // On the BEAM other processes of the node can have names too, so the Elixir consistency tests look
  // only at the names they register.
  describe("registered_names/0", () => {
    it("no names", () => {
      assertBoxedStrictEqual(registered_names(), Type.list());
    });

    it("the names of all processes", () => {
      register_name(name1, pid1, resolver);
      register_name(name2, pid2, resolver);

      assert.sameDeepMembers(Type.listToArray(registered_names()), [
        name1,
        name2,
      ]);
    });
  });

  describe("unregister_name/1", () => {
    it("registered name", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(unregister_name(name1), ok);
      assertBoxedStrictEqual(whereis_name(name1), undefinedAtom);
      assertBoxedStrictEqual(register_name(name2, pid1, resolver), yes);
    });

    it("name nobody has", () => {
      assertBoxedStrictEqual(unregister_name(name1), ok);
    });
  });

  describe("whereis_name/1", () => {
    it("registered name", () => {
      register_name(name1, pid1, resolver);

      assertBoxedStrictEqual(whereis_name(name1), pid1);
    });

    it("name nobody has", () => {
      assertBoxedStrictEqual(whereis_name(name1), undefinedAtom);
    });

    it("tells 1 from 1.0", () => {
      register_name(Type.integer(1), pid1, resolver);

      assertBoxedStrictEqual(whereis_name(Type.integer(1)), pid1);
      assertBoxedStrictEqual(whereis_name(Type.float(1.0)), undefinedAtom);
    });
  });
});
