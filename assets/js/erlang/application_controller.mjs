"use strict";

import Erlang_Lists from "./lists.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The client doesn't run the application_controller process, and keeps the application env in a store
// of its own (see ERTS.applicationEnv). So these functions are hand-ported, not compiled: OTP's
// versions send the process a request or read its ETS table ac_tab. check_conf_data/1 needs neither, and
// is ported for its size.
const Erlang_Application_Controller = {
  // Answers the requests that write the application env, and exits with noproc for any other one, as
  // gen_server:call/2,3 does when the process it calls isn't there. callArgs is a JS array of the args
  // of that call, which the exit reason holds.
  // The options of the requests are ignored: :persistent only matters when an application is loaded
  // again, which the client never does, and :timeout when a process has to answer.
  // Start _call/2
  "_call/2": (request, callArgs) => {
    const [tag, ...params] = Type.isTuple(request)
      ? Type.tupleToArray(request)
      : [request];

    const signature = `${Type.atomToString(tag)}/${params.length}`;

    switch (signature) {
      case "set_env/2": {
        const [config, _opts] = params;

        // application_controller:set_env/2 has checked the config by now.
        for (const appConfig of Type.listToArray(config)) {
          const [app, env] = Type.tupleToArray(appConfig);

          for (const entry of Type.listToArray(env)) {
            const [key, value] = Type.tupleToArray(entry);
            ERTS.applicationEnv.put(app, key, value);
          }
        }

        return Type.atom("ok");
      }

      case "set_env/4": {
        const [app, key, value, _opts] = params;
        ERTS.applicationEnv.put(app, key, value);

        return Type.atom("ok");
      }

      case "unset_env/3": {
        const [app, key, _opts] = params;
        ERTS.applicationEnv.delete(app, key);

        return Type.atom("ok");
      }
    }

    const call = Type.tuple([
      Type.atom("gen_server"),
      Type.atom("call"),
      Type.list(callArgs),
    ]);

    Interpreter.raiseFromCaller(
      "exit",
      Type.tuple([Type.atom("noproc"), call]),
    );
  },
  // End _call/2
  // Deps: []

  // A local function of :application_controller, which its requests with the default timeout go
  // through.
  // Start call/1
  "call/1": (request) =>
    Erlang_Application_Controller["_call/2"](request, [
      Type.atom("application_controller"),
      request,
    ]),
  // End call/1
  // Deps: [:application_controller._call/2]

  // A local function of :application_controller, which its requests with a timeout go through.
  // Start call/2
  "call/2": (request, timeout) =>
    Erlang_Application_Controller["_call/2"](request, [
      Type.atom("application_controller"),
      request,
      timeout,
    ]),
  // End call/2
  // Deps: [:application_controller._call/2]

  // Hand-ported for the bundle size: compiled, it adds 66 KB gzipped to each page that calls
  // Application.put_all_env/1,2, only to print the wrong term of an invalid config with ~tp. The port
  // prints it with io_lib:write/2, and adds 12 KB. So a string or a charlist in the term is printed as
  // numbers, and a long term on one line. The rest is the same as on the BEAM, the order of the checks
  // too.
  // Start check_conf_data/1
  "check_conf_data/1": (config) => {
    const buildError = (text) =>
      Type.tuple([Type.atom("error"), Type.charlist(text)]);

    const print = (term) => {
      const chars = Interpreter.moduleProxy(Type.atom("io_lib"))["write/2"](
        term,
        Type.keywordList([[Type.atom("encoding"), Type.atom("unicode")]]),
      );

      return Type.listToArray(Erlang_Lists["flatten/1"](chars))
        .map((char) => String.fromCodePoint(Type.integerToNumber(char)))
        .join("");
    };

    const isPair = (term) => Type.isTuple(term) && Type.tupleSize(term) === 2;

    // Raises badarg when it gets to an improper tail, as on the BEAM, so the loops below never see one.
    const hasKey = (key, tuples) =>
      Type.isTrue(Erlang_Lists["keymember/3"](key, Type.integer(1), tuples));

    const isDistributedEntry = (term) => {
      if (!Type.isTuple(term)) {
        return false;
      }

      const items = Type.tupleToArray(term);
      const [app, time] = items;

      return (
        (items.length === 2 ||
          (items.length === 3 &&
            (Type.isInteger(time) ||
              Interpreter.isStrictlyEqual(time, Type.atom("infinity"))))) &&
        Type.isAtom(app) &&
        Type.isList(items.at(-1))
      );
    };

    const isDistributedValue = (value) =>
      Type.isProperList(value) &&
      Type.listToArray(value).every((entry) => isDistributedEntry(entry));

    // Gives the text of the first error in the env of an app, or null.
    const findEnvError = (appName, env) => {
      for (
        let rest = env;
        !Type.isEmptyList(rest);
        rest = Type.listTail(rest)
      ) {
        const entry = Type.listHead(rest);

        if (!isPair(entry)) {
          return `application: ${appName}; invalid parameter: ${print(entry)}`;
        }

        const [key, value] = Type.tupleToArray(entry);

        if (!Type.isAtom(key)) {
          return `application: ${appName}; invalid parameter name: ${print(key)}`;
        }

        const keyName = Type.atomToString(key);

        if (hasKey(key, Type.listTail(rest))) {
          return `application: ${appName}; duplicate parameter: ${keyName}`;
        }

        if (
          appName === "kernel" &&
          keyName === "distributed" &&
          !isDistributedValue(value)
        ) {
          return "application: kernel; erroneous parameter: distributed";
        }
      }

      return null;
    };

    if (!Type.isList(config)) {
      return buildError(
        "configuration must be a list ended by <dot><whitespace>",
      );
    }

    for (
      let rest = config;
      !Type.isEmptyList(rest);
      rest = Type.listTail(rest)
    ) {
      const appConfig = Type.listHead(rest);

      if (!isPair(appConfig)) {
        return buildError(`invalid application config: ${print(appConfig)}`);
      }

      const [app, env] = Type.tupleToArray(appConfig);

      if (!Type.isList(env)) {
        return buildError(
          `application: ${print(app)}; parameters must be a list`,
        );
      }

      if (!Type.isAtom(app)) {
        return buildError(
          `application: ${print(app)}; application name must be an atom`,
        );
      }

      const appName = Type.atomToString(app);

      if (hasKey(app, Type.listTail(rest))) {
        return buildError(`duplicate application config: ${appName}`);
      }

      const envError = findEnvError(appName, env);

      if (envError !== null) {
        return buildError(envError);
      }
    }

    return Type.atom("ok");
  },
  // End check_conf_data/1
  // Deps: [:io_lib.write/2, :lists.flatten/1, :lists.keymember/3]

  // The BEAM takes an app named :_ or like :"$1" as a match pattern. Here it's a plain name.
  // Start get_all_env/1
  "get_all_env/1": (app) => ERTS.applicationEnv.getAll(app),
  // End get_all_env/1
  // Deps: []

  // The functions below take a group leader and answer for the application it belongs to. No process on
  // the client belongs to one, so they give what the BEAM gives for a process of no application.

  // Start get_application/1
  "get_application/1": (_groupLeader) => Type.atom("undefined"),
  // End get_application/1
  // Deps: []

  // Start get_pid_all_env/1
  "get_pid_all_env/1": (_groupLeader) => Type.list(),
  // End get_pid_all_env/1
  // Deps: []

  // Start get_pid_all_key/1
  "get_pid_all_key/1": (_groupLeader) => Type.list(),
  // End get_pid_all_key/1
  // Deps: []

  // Start get_pid_env/2
  "get_pid_env/2": (_groupLeader, _key) => Type.atom("undefined"),
  // End get_pid_env/2
  // Deps: []

  // Start get_pid_key/2
  "get_pid_key/2": (_groupLeader, _key) => Type.atom("undefined"),
  // End get_pid_key/2
  // Deps: []
};

export default Erlang_Application_Controller;
