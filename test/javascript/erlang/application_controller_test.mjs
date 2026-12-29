"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildArgumentErrorMsg,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Erlang_Application_Controller from "../../../assets/js/erlang/application_controller.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const app = Type.atom("my_app");
const key = Type.atom("my_key");
const ok = Type.atom("ok");

function assertNoprocExit(callable, callArgs) {
  let error;

  try {
    callable();
  } catch (e) {
    error = e;
  }

  const reason = Type.tuple([
    Type.atom("noproc"),
    Type.tuple([
      Type.atom("gen_server"),
      Type.atom("call"),
      Type.list(callArgs),
    ]),
  ]);

  assert.instanceOf(error, HologramBoxedError);
  assert.deepStrictEqual(error.kind, Type.atom("exit"));
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  assert.deepStrictEqual(error.value, reason);
}

function getEnv(app, key) {
  return ERTS.applicationEnv.get(app, key, null);
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/application_controller_test.exs
// Always update both together.

describe("Erlang_Application_Controller", () => {
  afterEach(() => {
    ERTS.applicationEnv.clear();
  });

  // The BEAM doesn't export call/1 and call/2, so the Elixir consistency tests send the same requests
  // through the exported functions that make them.
  describe("call/1", () => {
    const call = Erlang_Application_Controller["call/1"];

    it("sets a key", () => {
      const request = Type.tuple([
        Type.atom("set_env"),
        app,
        key,
        Type.integer(1),
        Type.list(),
      ]);

      assertBoxedStrictEqual(call(request), ok);
      assert.deepStrictEqual(getEnv(app, key), Type.integer(1));
    });

    it("deletes a key", () => {
      ERTS.applicationEnv.put(app, key, Type.integer(1));

      const request = Type.tuple([
        Type.atom("unset_env"),
        app,
        key,
        Type.list(),
      ]);

      assertBoxedStrictEqual(call(request), ok);
      assert.isNull(getEnv(app, key));
    });

    // No Elixir consistency test, since the BEAM always runs the application_controller process.
    it("exits with noproc for any other request", () => {
      const requests = [
        Type.atom("which_applications"),
        Type.tuple([Type.atom("is_running"), app]),
      ];

      for (const request of requests) {
        assertNoprocExit(
          () => call(request),
          [Type.atom("application_controller"), request],
        );
      }
    });
  });

  describe("call/2", () => {
    const call = Erlang_Application_Controller["call/2"];
    const timeout = Type.integer(5000);

    const setEnvRequest = (app, key, value, opts = Type.list()) =>
      Type.tuple([Type.atom("set_env"), app, key, value, opts]);

    const unsetEnvRequest = (app, key, opts = Type.list()) =>
      Type.tuple([Type.atom("unset_env"), app, key, opts]);

    it("sets a key", () => {
      const result = call(setEnvRequest(app, key, Type.integer(1)), timeout);

      assertBoxedStrictEqual(result, ok);
      assert.deepStrictEqual(getEnv(app, key), Type.integer(1));
    });

    it("sets a key that has a value", () => {
      ERTS.applicationEnv.put(app, key, Type.integer(1));

      const result = call(setEnvRequest(app, key, Type.integer(2)), timeout);

      assertBoxedStrictEqual(result, ok);
      assert.deepStrictEqual(getEnv(app, key), Type.integer(2));
    });

    it("sets a key with an app and a key that are not atoms", () => {
      const stringApp = Type.bitstring("my_app");
      const stringKey = Type.bitstring("my_key");

      const result = call(
        setEnvRequest(stringApp, stringKey, Type.integer(1)),
        timeout,
      );

      assertBoxedStrictEqual(result, ok);
      assert.deepStrictEqual(getEnv(stringApp, stringKey), Type.integer(1));
      assert.isNull(getEnv(app, key));
    });

    it("sets and deletes a key with the :persistent and :timeout options", () => {
      const opts = Type.keywordList([
        [Type.atom("persistent"), Type.boolean(true)],
        [Type.atom("timeout"), Type.atom("infinity")],
      ]);

      const infinity = Type.atom("infinity");

      assertBoxedStrictEqual(
        call(setEnvRequest(app, key, Type.integer(1), opts), infinity),
        ok,
      );

      assert.deepStrictEqual(getEnv(app, key), Type.integer(1));

      assertBoxedStrictEqual(
        call(unsetEnvRequest(app, key, opts), infinity),
        ok,
      );

      assert.isNull(getEnv(app, key));
    });

    it("sets the keys of a config and keeps the other ones", () => {
      const otherApp = Type.atom("my_other_app");
      const newKey = Type.atom("my_new_key");
      const keptKey = Type.atom("my_kept_key");

      ERTS.applicationEnv.put(app, key, Type.integer(1));
      ERTS.applicationEnv.put(app, keptKey, Type.integer(2));

      const config = Type.keywordList([
        [
          app,
          Type.keywordList([
            [key, Type.integer(3)],
            [newKey, Type.integer(4)],
          ]),
        ],
        [otherApp, Type.keywordList([[key, Type.integer(5)]])],
      ]);

      const request = Type.tuple([Type.atom("set_env"), config, Type.list()]);

      assertBoxedStrictEqual(call(request, timeout), ok);
      assert.deepStrictEqual(getEnv(app, key), Type.integer(3));
      assert.deepStrictEqual(getEnv(app, newKey), Type.integer(4));
      assert.deepStrictEqual(getEnv(app, keptKey), Type.integer(2));
      assert.deepStrictEqual(getEnv(otherApp, key), Type.integer(5));
    });

    it("sets nothing for an empty config", () => {
      const request = Type.tuple([
        Type.atom("set_env"),
        Type.list(),
        Type.list(),
      ]);

      assertBoxedStrictEqual(call(request, timeout), ok);
    });

    it("deletes a key", () => {
      ERTS.applicationEnv.put(app, key, Type.integer(1));

      assertBoxedStrictEqual(call(unsetEnvRequest(app, key), timeout), ok);
      assert.isNull(getEnv(app, key));
    });

    it("deletes a key that isn't set", () => {
      assertBoxedStrictEqual(call(unsetEnvRequest(app, key), timeout), ok);
    });

    // No Elixir consistency test, since the BEAM always runs the application_controller process.
    it("exits with noproc for any other request", () => {
      const request = Type.tuple([Type.atom("stop_application"), app]);
      const infinity = Type.atom("infinity");

      assertNoprocExit(
        () => call(request, infinity),
        [Type.atom("application_controller"), request, infinity],
      );
    });
  });

  // The unit tests have no compiled io_lib. The real one is tested in
  // test/elixir/hologram/compiler/bytecode/differential_test.exs.
  describe("check_conf_data/1", () => {
    const check_conf_data = Erlang_Application_Controller["check_conf_data/1"];
    const myApp = Type.atom("my_app");
    const abc = Type.atom("abc");
    const a = Type.atom("a");
    const one = Type.integer(1);

    let originalIoLib, write;

    beforeEach(() => {
      originalIoLib = globalThis.Erlang_Io_Lib;

      // A nested list, since the real one gives nested chars too.
      write = sinon.spy((term, _opts) =>
        Type.list([Type.charlist(Interpreter.inspect(term).replace(":", ""))]),
      );

      globalThis.Erlang_Io_Lib = {"write/2": write};
    });

    afterEach(() => {
      if (originalIoLib === undefined) {
        delete globalThis.Erlang_Io_Lib;
      } else {
        globalThis.Erlang_Io_Lib = originalIoLib;
      }
    });

    const configOf = (app, env) => Type.keywordList([[app, env]]);

    const assertError = (config, text) =>
      assertBoxedStrictEqual(
        check_conf_data(config),
        Type.tuple([Type.atom("error"), Type.charlist(text)]),
      );

    const assertBadarg = (config) =>
      assertBoxedError(
        () => check_conf_data(config),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );

    it("valid config", () => {
      const env = Type.keywordList([
        [a, one],
        [Type.atom("b"), Type.integer(2)],
      ]);

      const config = Type.keywordList([
        [myApp, env],
        [Type.atom("my_other_app"), Type.list()],
      ]);

      assertBoxedStrictEqual(check_conf_data(Type.list()), ok);
      assertBoxedStrictEqual(check_conf_data(config), ok);
    });

    it("config that is not a list", () => {
      assertError(
        abc,
        "configuration must be a list ended by <dot><whitespace>",
      );
    });

    it("improper config", () => {
      assertBadarg(Type.improperList([Type.tuple([myApp, Type.list()]), abc]));
    });

    it("app config that is not a pair", () => {
      assertError(Type.list([abc]), "invalid application config: abc");

      sinon.assert.calledOnceWithExactly(
        write,
        abc,
        Type.keywordList([[Type.atom("encoding"), Type.atom("unicode")]]),
      );
    });

    it("app name that is not an atom", () => {
      assertError(
        configOf(one, Type.list()),
        "application: 1; application name must be an atom",
      );
    });

    it("env that is not a list", () => {
      assertError(
        configOf(myApp, one),
        "application: my_app; parameters must be a list",
      );
    });

    it("duplicate app, reported before a bad parameter of the first one", () => {
      const config = Type.keywordList([
        [myApp, Type.list([abc])],
        [myApp, Type.list()],
      ]);

      assertError(config, "duplicate application config: my_app");
    });

    it("parameter that is not a pair", () => {
      assertError(
        configOf(myApp, Type.list([abc])),
        "application: my_app; invalid parameter: abc",
      );
    });

    it("parameter name that is not an atom", () => {
      assertError(
        configOf(myApp, Type.keywordList([[one, Type.integer(2)]])),
        "application: my_app; invalid parameter name: 1",
      );
    });

    it("duplicate parameter", () => {
      const env = Type.keywordList([
        [a, one],
        [Type.atom("b"), Type.integer(2)],
        [a, Type.integer(3)],
      ]);

      assertError(
        configOf(myApp, env),
        "application: my_app; duplicate parameter: a",
      );
    });

    it("improper env", () => {
      assertBadarg(
        configOf(myApp, Type.improperList([Type.tuple([a, one]), abc])),
      );
    });

    it("valid distributed parameter of kernel", () => {
      const distributed = Type.list([
        Type.tuple([a, Type.list()]),
        Type.tuple([Type.atom("b"), one, Type.list([Type.atom("c")])]),
        Type.tuple([Type.atom("d"), Type.atom("infinity"), Type.list()]),
      ]);

      const env = Type.list([
        Type.tuple([Type.atom("distributed"), distributed]),
        abc,
      ]);

      assertError(
        configOf(Type.atom("kernel"), env),
        "application: kernel; invalid parameter: abc",
      );
    });

    it("invalid distributed parameter of kernel", () => {
      const values = [
        abc,
        Type.list([abc]),
        Type.list([Type.tuple([a, Type.float(1.5), Type.list()])]),
        Type.improperList([Type.tuple([a, Type.list()]), abc]),
      ];

      for (const value of values) {
        assertError(
          configOf(
            Type.atom("kernel"),
            Type.keywordList([[Type.atom("distributed"), value]]),
          ),
          "application: kernel; erroneous parameter: distributed",
        );
      }
    });
  });

  describe("get_all_env/1", () => {
    const get_all_env = Erlang_Application_Controller["get_all_env/1"];

    it("app with an env", () => {
      const otherKey = Type.atom("my_other_key");

      ERTS.applicationEnv.put(app, key, Type.integer(1));
      ERTS.applicationEnv.put(app, otherKey, Type.nil());

      const expected = Type.keywordList([
        [key, Type.integer(1)],
        [otherKey, Type.nil()],
      ]);

      assert.deepStrictEqual(get_all_env(app), expected);
    });

    it("app with no env", () => {
      assert.deepStrictEqual(
        get_all_env(Type.atom("no_such_app")),
        Type.list(),
      );
    });

    it("app that is not an atom", () => {
      ERTS.applicationEnv.put(app, key, Type.integer(1));

      assert.deepStrictEqual(
        get_all_env(Type.bitstring("my_app")),
        Type.list(),
      );
    });
  });

  it("get_application/1", () => {
    const get_application = Erlang_Application_Controller["get_application/1"];

    assert.deepStrictEqual(
      get_application(ERTS.groupLeader),
      Type.atom("undefined"),
    );
  });

  it("get_pid_all_env/1", () => {
    const get_pid_all_env = Erlang_Application_Controller["get_pid_all_env/1"];

    assert.deepStrictEqual(get_pid_all_env(ERTS.groupLeader), Type.list());
  });

  it("get_pid_all_key/1", () => {
    const get_pid_all_key = Erlang_Application_Controller["get_pid_all_key/1"];

    assert.deepStrictEqual(get_pid_all_key(ERTS.groupLeader), Type.list());
  });

  it("get_pid_env/2", () => {
    const get_pid_env = Erlang_Application_Controller["get_pid_env/2"];

    assert.deepStrictEqual(
      get_pid_env(ERTS.groupLeader, key),
      Type.atom("undefined"),
    );
  });

  it("get_pid_key/2", () => {
    const get_pid_key = Erlang_Application_Controller["get_pid_key/2"];

    assert.deepStrictEqual(
      get_pid_key(ERTS.groupLeader, Type.atom("vsn")),
      Type.atom("undefined"),
    );
  });
});
