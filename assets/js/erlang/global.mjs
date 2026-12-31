"use strict";

import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The client doesn't run the global_name_server process, and keeps the global names in a registry of
// its own (see ERTS.globalNames). So these functions are hand-ported, not compiled: OTP's versions
// send the process a request or read its ETS tables. The process would also add 70 KB gzipped to
// each page with a GenServer, since gen_server calls global for a name of the form {global, Name}.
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

  // Start re_register_name/3
  "re_register_name/3": (name, pid, resolver) => {
    Erlang_Global["_check_args/4"]("re_register_name", name, pid, resolver);

    ERTS.globalNames.register(name, pid);

    return Type.atom("yes");
  },
  // End re_register_name/3
  // Deps: [:global._check_args/4]

  // Start register_name/3
  "register_name/3": (name, pid, resolver) => {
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
        Interpreter.moduleProxy(Type.atom("logger"))["log/3"](
          Type.atom("error"),
          Type.charlist("global: ~w registered under several names: ~tw\n"),
          Type.list([pid, Type.list([name, ...otherNames])]),
        );

        return Type.atom("no");
      }
    }

    ERTS.globalNames.register(name, pid);

    return Type.atom("yes");
  },
  // End register_name/3
  // Deps: [:global._check_args/4, :logger.log/3]

  // Undocumented in OTP, for the processes of a C node. Unlike register_name/3, it takes any resolver
  // and gives a process a second name without an error. On the BEAM the global_name_server process
  // also links to the PID, which the client can't show, since it doesn't run that process.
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
