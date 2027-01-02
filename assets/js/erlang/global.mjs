"use strict";

import Erlang_Lists from "./lists.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";
import WaitingCall from "../erts/waiting_call.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The client keeps the global names in a registry of its own (see ERTS.globalNames), not in its
// global_name_server process (see lib/hologram/global_name_server.ex). So these functions are
// hand-ported, not compiled: OTP's versions send the process a request or read its ETS tables. OTP's
// process would also add 70 KB gzipped to each page with a GenServer, since gen_server calls global
// for a name of the form {global, Name}.
//
// On the BEAM the process keeps the global locks too, so the two functions that ask it to take and to
// free one are hand-ported as well, with the locks in the same registry. They never wait: the
// functions that retry until a lock is free, like set_lock/3 and trans/4, are compiled and call them.
// The client is the only node that can answer, so a lock on other nodes alone keeps nobody out. Unlike
// on the BEAM, the functions that register and unregister names don't wait while other code holds a
// lock on the resource global, which OTP's docs of set_lock/3 say not to use.
const Erlang_Global = {
  // Raises for the public port with the given name (a JS string) when its args are invalid. The
  // resolver itself is never called: it picks one of two processes that took the name on different
  // nodes, when those connect.
  // Start _check_args/4
  "_check_args/4": (functionName, name, pid, resolver) => {
    if (!Type.isPid(pid)) {
      Interpreter.raiseFunctionClauseError("global", functionName, 3, [
        name,
        pid,
        resolver,
      ]);
    }

    const isResolver = Type.isTuple(resolver)
      ? Type.tupleSize(resolver) === 2 &&
        Type.tupleToArray(resolver).every((item) => Type.isAtom(item))
      : Type.isAnonymousFunction(resolver) && resolver.arity === 3;

    if (!isResolver) {
      Interpreter.raiseFunctionClauseError("global", "allow_tuple_fun", 1, [
        resolver,
      ]);
    }
  },
  // End _check_args/4
  // Deps: []

  // Gives the lock ID's parts and the running process's PID to the action (a JS function) for each time
  // the client's node is in the list, and skips the other nodes. It acts on a node before it looks at
  // the next item, as the BEAM sends its requests one by one, so the nodes before an invalid item have
  // got theirs when this raises. It raises for the public port with the given name (a JS string), while
  // on the BEAM the trace starts at gen_server:mc_send/6.
  // Start _for_client_node/4
  "_for_client_node/4": (functionName, id, nodes, action) => {
    const [resourceId, requesterId] = Type.tupleToArray(id);
    const pid = ERTS.scheduler?.current().pid ?? ERTS.INIT_PID;

    let headsLeft = Type.listLength(nodes) - (Type.isProperList(nodes) ? 0 : 1);

    for (const node of Type.listItems(nodes)) {
      if (headsLeft-- === 0 || !Type.isAtom(node)) {
        Interpreter.raiseBifError(
          "badarg",
          "global",
          functionName,
          [id, nodes],
          null,
        );
      }

      if (Type.atomToString(node) === ERTS.nodeTable.CLIENT_NODE) {
        action(resourceId, requesterId, pid);
      }
    }
  },
  // End _for_client_node/4
  // Deps: []

  // Start del_lock/2
  "del_lock/2": (id, nodes) => {
    if (!Type.isTuple(id) || Type.tupleSize(id) !== 2) {
      Interpreter.raiseFunctionClauseError("global", "del_lock", 2, [
        id,
        nodes,
      ]);
    }

    if (!Type.isList(nodes)) {
      Interpreter.raiseFunctionClauseError(
        "gen_server",
        "multi_call",
        3,
        [
          nodes,
          Type.atom("global_name_server"),
          Type.tuple([Type.atom("del_lock"), id]),
        ],
        {function: "del_lock", arityOrArgs: 2},
      );
    }

    Erlang_Global["_for_client_node/4"](
      "del_lock",
      id,
      nodes,
      ERTS.globalNames.unlock,
    );

    return Type.boolean(true);
  },
  // End del_lock/2
  // Deps: [:global._for_client_node/4]

  // Start re_register_name/3
  "re_register_name/3": (name, pid, resolver) => {
    Erlang_Global["_check_args/4"]("re_register_name", name, pid, resolver);

    ERTS.globalNames.register(name, pid);

    return Type.atom("yes");
  },
  // End re_register_name/3
  // Deps: [:global._check_args/4]

  // A process that has a name already gets no second one, and that's logged. On the BEAM a process of the
  // global_name_server logs it, and the name is refused once it has. Here a process started for it does
  // (see lib/hologram/logger.ex), so a log handler of the app's own can wait.
  //
  // The scheduler's entry block of this function gives it one more argument, canWait. When it's true, it
  // returns a WaitingCall (erts/waiting_call.mjs) in place of the result when it logs. Without it, it
  // doesn't wait until the message is logged.
  // Start register_name/3
  "register_name/3": (name, pid, resolver, canWait) => {
    Erlang_Global["_check_args/4"]("register_name", name, pid, resolver);

    if (ERTS.globalNames.lookup(name) !== null) {
      return Type.atom("no");
    }

    const otherNames = ERTS.globalNames.namesOf(pid);

    if (otherNames.length > 0) {
      const action = ERTS.applicationEnv.get(
        Type.atom("kernel"),
        Type.atom("global_multi_name_action"),
        null,
      );

      const isAllowed =
        action !== null &&
        Interpreter.isStrictlyEqual(action, Type.atom("allow"));

      if (!isAllowed) {
        const logArgs = [
          Type.atom("error"),
          Type.charlist("global: ~w registered under several names: ~tw\n"),
          Type.list([pid, Type.list([name, ...otherNames])]),
        ];

        const refuse = () => Type.atom("no");

        if (canWait) {
          return new WaitingCall(
            (scheduler) =>
              scheduler.apply(
                Type.atom("hologram_logger"),
                Type.atom("log_apart"),
                Type.list(logArgs),
              ),
            refuse,
          );
        }

        Interpreter.moduleProxy(Type.atom("hologram_logger"))["log_apart/3"](
          ...logArgs,
        );

        return refuse();
      }
    }

    ERTS.globalNames.register(name, pid);

    return Type.atom("yes");
  },
  // End register_name/3
  // Deps: [:global._check_args/4, :hologram_logger.log_apart/3]

  // Undocumented in OTP, for the processes of a C node. Unlike register_name/3, it takes any resolver
  // and gives a process a second name without an error. On the BEAM the global_name_server process
  // also links to the PID. The client's doesn't, since the names aren't kept in it.
  // Start register_name_external/3
  "register_name_external/3": (name, pid, resolver) => {
    if (!Type.isPid(pid)) {
      Interpreter.raiseFunctionClauseError(
        "global",
        "register_name_external",
        3,
        [name, pid, resolver],
      );
    }

    if (ERTS.globalNames.lookup(name) !== null) {
      return Type.atom("no");
    }

    ERTS.globalNames.register(name, pid);

    return Type.atom("yes");
  },
  // End register_name_external/3
  // Deps: []

  // Start registered_names/0
  "registered_names/0": () => Type.list(ERTS.globalNames.names()),
  // End registered_names/0
  // Deps: []

  // Private in OTP. Its only caller that the client reaches is set_lock/4, which checks that the ID is a
  // pair. When lists:member/2 raises, the trace lacks the frame of OTP's private local_lock_check/2,
  // which calls it on the BEAM.
  // Start set_lock_on_nodes/2
  "set_lock_on_nodes/2": (id, nodes) => {
    const clientNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);

    // A lock that is taken gives false before the other items are looked at, as on the BEAM, so an
    // invalid one doesn't raise then.
    if (
      Type.isTrue(Erlang_Lists["member/2"](clientNode, nodes)) &&
      !ERTS.globalNames.isLockable(...Type.tupleToArray(id))
    ) {
      return Type.boolean(false);
    }

    Erlang_Global["_for_client_node/4"](
      "set_lock_on_nodes",
      id,
      nodes,
      ERTS.globalNames.lock,
    );

    return Type.boolean(true);
  },
  // End set_lock_on_nodes/2
  // Deps: [:global._for_client_node/4, :lists.member/2]

  // Start unregister_name/1
  "unregister_name/1": (name) => {
    ERTS.globalNames.unregister(name);

    return Type.atom("ok");
  },
  // End unregister_name/1
  // Deps: []

  // Start whereis_name/1
  "whereis_name/1": (name) =>
    ERTS.globalNames.lookup(name) ?? Type.atom("undefined"),
  // End whereis_name/1
  // Deps: []
};

export default Erlang_Global;
