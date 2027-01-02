"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedStrictEqual,
  assertBoxedTrue,
  assertPortOnceInTrace,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  raiseWithFrames,
  sinon,
} from "../support/helpers.mjs";

import Erlang_Global from "../../../assets/js/erlang/global.mjs";
import Erlang_Hologram_Logger from "../../../assets/js/erlang/hologram_logger.mjs";
import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";

defineRuntimeGlobals();

const del_lock = Erlang_Global["del_lock/2"];
const re_register_name = Erlang_Global["re_register_name/3"];
const register_name = Erlang_Global["register_name/3"];
const register_name_external = Erlang_Global["register_name_external/3"];
const registered_names = Erlang_Global["registered_names/0"];
const set_lock_on_nodes = Erlang_Global["set_lock_on_nodes/2"];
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

const clientNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);
const otherNode = Type.atom("my_node@my_host");

const resource = Type.atom("my_resource");
const lockId = Type.tuple([resource, Type.atom("my_requester_1")]);
const otherLockId = Type.tuple([resource, Type.atom("my_requester_2")]);

const badarg = ["ArgumentError", "argument error"];
const notList = ["ArgumentError", buildArgumentErrorMsg(2, "not a list")];

const notProperList = [
  "ArgumentError",
  buildArgumentErrorMsg(2, "not a proper list"),
];

// The node lists that both functions of global locks are tested with:
// - hasNode: whether lists:member/2 finds the client's node, so a taken lock gives false
// - reachesNode: whether the walk gets to the client's node before it ends or raises
// - setError, delError: the type and the message of the error each function raises, if any
const nodeLists = [
  {
    title: "empty list",
    nodes: Type.list(),
    hasNode: false,
    reachesNode: false,
  },
  {
    title: "own node",
    nodes: Type.list([clientNode]),
    hasNode: true,
    reachesNode: true,
  },
  {
    title: "own node twice",
    nodes: Type.list([clientNode, clientNode]),
    hasNode: true,
    reachesNode: true,
  },
  {
    title: "another node",
    nodes: Type.list([otherNode]),
    hasNode: false,
    reachesNode: false,
  },
  {
    title: "another node before own node",
    nodes: Type.list([otherNode, clientNode]),
    hasNode: true,
    reachesNode: true,
  },
  {
    title: "another node after own node",
    nodes: Type.list([clientNode, otherNode]),
    hasNode: true,
    reachesNode: true,
  },
  {
    title: "not a list",
    nodes: Type.atom("abc"),
    hasNode: false,
    reachesNode: false,
    setError: notList,
    delError: [
      "FunctionClauseError",
      buildFunctionClauseErrorMsg(":gen_server.multi_call/3", [
        Type.atom("abc"),
        Type.atom("global_name_server"),
        Type.tuple([Type.atom("del_lock"), lockId]),
      ]),
    ],
  },
  {
    title: "improper list with own node",
    nodes: Type.improperList([clientNode, otherNode]),
    hasNode: true,
    reachesNode: true,
    setError: badarg,
    delError: badarg,
  },
  {
    title: "improper list without own node",
    nodes: Type.improperList([otherNode, clientNode]),
    hasNode: false,
    reachesNode: false,
    setError: notProperList,
    delError: badarg,
  },
  {
    title: "non-atom before own node",
    nodes: Type.list([Type.integer(1), clientNode]),
    hasNode: true,
    reachesNode: false,
    setError: badarg,
    delError: badarg,
  },
  {
    title: "non-atom after own node",
    nodes: Type.list([clientNode, Type.integer(1)]),
    hasNode: true,
    reachesNode: true,
    setError: badarg,
    delError: badarg,
  },
];

// Checks that the function returns true, or raises the error, given as its type and message.
function assertTrueOrError(callable, error) {
  if (error) {
    assertBoxedError(callable, ...error);
  } else {
    assertBoxedTrue(callable());
  }
}

// Calls the function in a new process, which stays alive, and returns the result.
function callInOtherProcess(callable) {
  let result;

  Scheduler.spawn(() => {
    result = callable();

    return Scheduler.pause(null);
  }, []);

  Scheduler.run();

  return result;
}

function funOfArity(arity) {
  return Type.functionCapture("MyModule", "my_fun", arity, []);
}

function isFree() {
  return ERTS.globalNames.isLockable(...Type.tupleToArray(otherLockId));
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
  let deadPid, log, originalLogApart, pid1, pid2;

  beforeEach(() => {
    Scheduler.reset();
    ERTS.scheduler = Scheduler;

    pid1 = spawnWaiting();
    pid2 = spawnWaiting();
    deadPid = Scheduler.pidFor(123);

    // The unit tests have no compiled logger.
    log = sinon.spy(() => ok);
    originalLogApart = Erlang_Hologram_Logger["log_apart/3"];
    Erlang_Hologram_Logger["log_apart/3"] = log;
  });

  afterEach(() => {
    if (originalLogApart === undefined) {
      delete Erlang_Hologram_Logger["log_apart/3"];
    } else {
      Erlang_Hologram_Logger["log_apart/3"] = originalLogApart;
    }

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

  describe("del_lock/2", () => {
    describe("node lists", () => {
      for (const {title, nodes, reachesNode, delError} of nodeLists) {
        it(title, () => {
          set_lock_on_nodes(lockId, Type.list([clientNode]));

          assertTrueOrError(() => del_lock(lockId, nodes), delError);
          assert.strictEqual(isFree(), reachesNode);
        });
      }
    });

    it("resource nobody locked", () => {
      assertBoxedTrue(del_lock(lockId, Type.list([clientNode])));
    });

    it("keeps the lock of another requester ID", () => {
      set_lock_on_nodes(lockId, Type.list([clientNode]));

      assertBoxedTrue(del_lock(otherLockId, Type.list([clientNode])));
      assert.isFalse(isFree());
    });

    it("keeps the lock of another process with the same requester ID", () => {
      callInOtherProcess(() =>
        set_lock_on_nodes(lockId, Type.list([clientNode])),
      );

      assertBoxedTrue(del_lock(lockId, Type.list([clientNode])));
      assert.isFalse(isFree());
    });

    it("raises FunctionClauseError if the ID is not a pair, before it checks the nodes", () => {
      for (const id of [
        Type.atom("abc"),
        Type.tuple([resource]),
        Type.tuple([resource, Type.integer(1), Type.integer(2)]),
      ]) {
        const args = [id, Type.atom("abc")];

        assertBoxedError(
          () => del_lock(...args),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":global.del_lock/2", args),
        );
      }
    });

    it("is in the trace under gen_server:multi_call/3 when the nodes are not a list", () => {
      const port = Interpreter.defineErlangFunction(
        "global",
        "del_lock",
        2,
        del_lock,
        false,
      );

      const error = raiseWithFrames(() => port(lockId, Type.atom("abc")));

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => [
          frame.module,
          frame.function,
          frame.arityOrArgs,
        ]),
        [
          [
            "gen_server",
            "multi_call",
            Type.list([
              Type.atom("abc"),
              Type.atom("global_name_server"),
              Type.tuple([Type.atom("del_lock"), lockId]),
            ]),
          ],
          ["global", "del_lock", 2],
        ],
      );
    });

    // On the BEAM the trace starts at gen_server:mc_send/6, so this has no Elixir consistency test.
    it("is in the trace once when a node is invalid", () => {
      assertPortOnceInTrace(
        "global",
        Erlang_Global,
        "del_lock",
        [lockId, Type.list([Type.integer(1)])],
        "_for_client_node",
        4,
      );
    });
  });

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

    // Client-only, so it has no Elixir consistency test.
    it("refuses a second name with a WaitingCall that logs, when it can wait", () => {
      register_name(name1, pid1, resolver);

      const waitingCall = register_name(name2, pid1, resolver, true);

      assert.instanceOf(waitingCall, WaitingCall);
      sinon.assert.notCalled(log);

      const scheduler = {apply: sinon.stub().returns("my_entry")};

      assert.strictEqual(waitingCall.enter(scheduler), "my_entry");

      sinon.assert.calledOnceWithExactly(
        scheduler.apply,
        Type.atom("hologram_logger"),
        Type.atom("log_apart"),
        Type.list([
          Type.atom("error"),
          Type.charlist("global: ~w registered under several names: ~tw\n"),
          Type.list([pid1, Type.list([name2, name1])]),
        ]),
      );

      assertBoxedStrictEqual(waitingCall.finish(ok), no);
      assertBoxedStrictEqual(whereis_name(name2), undefinedAtom);
    });

    // Client-only, so it has no Elixir consistency test.
    it("gives its plain result when it can wait but doesn't log", () => {
      assertBoxedStrictEqual(register_name(name1, pid1, resolver, true), yes);
      assertBoxedStrictEqual(register_name(name1, pid2, resolver, true), no);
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

  // The function is private in OTP, so the Elixir consistency tests call set_lock/3 with no retries.
  describe("set_lock_on_nodes/2", () => {
    describe("node lists, free lock", () => {
      for (const {title, nodes, reachesNode, setError} of nodeLists) {
        it(title, () => {
          assertTrueOrError(() => set_lock_on_nodes(lockId, nodes), setError);
          assert.strictEqual(isFree(), !reachesNode);
        });
      }
    });

    describe("node lists, taken lock", () => {
      for (const {title, nodes, hasNode, setError} of nodeLists) {
        it(title, () => {
          callInOtherProcess(() =>
            set_lock_on_nodes(lockId, Type.list([clientNode])),
          );

          if (hasNode) {
            assertBoxedFalse(set_lock_on_nodes(otherLockId, nodes));
          } else {
            assertTrueOrError(
              () => set_lock_on_nodes(otherLockId, nodes),
              setError,
            );
          }

          assert.isFalse(isFree());
        });
      }
    });

    it("same process and requester ID twice", () => {
      const nodes = Type.list([clientNode]);

      assertBoxedTrue(set_lock_on_nodes(lockId, nodes));
      assertBoxedTrue(set_lock_on_nodes(lockId, nodes));

      del_lock(lockId, nodes);
      assert.isTrue(isFree());
    });

    it("same process, another requester ID", () => {
      const nodes = Type.list([clientNode]);

      assertBoxedTrue(set_lock_on_nodes(lockId, nodes));
      assertBoxedFalse(set_lock_on_nodes(otherLockId, nodes));
    });

    it("two processes with the same requester ID", () => {
      const nodes = Type.list([clientNode]);

      assertBoxedTrue(set_lock_on_nodes(lockId, nodes));

      assertBoxedTrue(
        callInOtherProcess(() => set_lock_on_nodes(lockId, nodes)),
      );

      del_lock(lockId, nodes);
      assert.isFalse(isFree());
    });

    // On the BEAM there's always a process, so this has no Elixir consistency test.
    it("takes the lock for the root process when there is no scheduler", () => {
      const nodes = Type.list([clientNode]);
      ERTS.scheduler = null;

      assertBoxedTrue(set_lock_on_nodes(lockId, nodes));
      assert.isFalse(isFree());

      ERTS.globalNames.releaseOwnedBy(ERTS.INIT_PID);
      assert.isTrue(isFree());
    });

    // On the BEAM the trace starts at gen_server:mc_send/6, so this has no Elixir consistency test.
    it("is in the trace once when a node is invalid", () => {
      assertPortOnceInTrace(
        "global",
        Erlang_Global,
        "set_lock_on_nodes",
        [lockId, Type.list([Type.integer(1)])],
        "_for_client_node",
        4,
      );
    });

    // On the BEAM the frame of the private local_lock_check/2 is between the two, so this has no Elixir
    // consistency test.
    it("is in the trace under lists:member/2 when the nodes are not a list", () => {
      const memberPort = Erlang_Lists["member/2"];

      // The ports wrapped the way a bundle registers them, so each pushes a frame of its own.
      const wrapPort = (module, name, port) =>
        Interpreter.defineErlangFunction(module, name, 2, port, false);

      Erlang_Lists["member/2"] = wrapPort("lists", "member", memberPort);

      let error;

      try {
        error = raiseWithFrames(() =>
          wrapPort(
            "global",
            "set_lock_on_nodes",
            set_lock_on_nodes,
          )(lockId, Type.atom("abc")),
        );
      } finally {
        Erlang_Lists["member/2"] = memberPort;
      }

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => [
          frame.module,
          frame.function,
          frame.arityOrArgs,
        ]),
        [
          ["lists", "member", Type.list([clientNode, Type.atom("abc")])],
          ["global", "set_lock_on_nodes", 2],
        ],
      );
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
