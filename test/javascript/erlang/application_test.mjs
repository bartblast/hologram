"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Application from "../../../assets/js/erlang/application.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/application_test.exs
// Always update both together.

describe("Erlang_Application", () => {
  describe("get_application/1", () => {
    const get_application = Erlang_Application["get_application/1"];

    before(() => {
      ERTS.registerModuleMetadata({
        MyModuleWithMetadata: {app: "my_app", file: "lib/my_module.ex"},
      });

      Interpreter.defineElixirFunction(
        "MyModuleWithoutMetadata",
        "my_fun",
        0,
        "public",
        [],
      );
    });

    after(() => {
      ERTS.moduleMetadata = {};
    });

    it("module belonging to an application", () => {
      const result = get_application(Type.alias("MyModuleWithMetadata"));

      const expected = Type.tuple([Type.atom("ok"), Type.atom("my_app")]);

      assert.deepStrictEqual(result, expected);
    });

    it("module carrying no metadata", () => {
      const result = get_application(Type.alias("MyModuleWithoutMetadata"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("module that isn't in the bundle", () => {
      const result = get_application(Type.alias("NoSuchModule"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("raises FunctionClauseError if the argument is not an atom", () => {
      assertBoxedError(
        () => get_application(Type.integer(123)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":application.get_application/1", [
          Type.integer(123),
        ]),
      );
    });
  });

  describe("get_env/2", () => {
    const get_env = Erlang_Application["get_env/2"];

    afterEach(() => {
      ERTS.applicationEnv.clear();
    });

    it("key set", () => {
      ERTS.applicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(123),
      );

      const result = get_env(Type.atom("my_app"), Type.atom("my_key"));
      const expected = Type.tuple([Type.atom("ok"), Type.integer(123)]);

      assert.deepStrictEqual(result, expected);
    });

    it("key not set", () => {
      ERTS.applicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(123),
      );

      const result = get_env(Type.atom("my_app"), Type.atom("other_key"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("app not set", () => {
      const result = get_env(Type.atom("no_such_app"), Type.atom("my_key"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("value is nil", () => {
      ERTS.applicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.nil(),
      );

      const result = get_env(Type.atom("my_app"), Type.atom("my_key"));
      const expected = Type.tuple([Type.atom("ok"), Type.nil()]);

      assert.deepStrictEqual(result, expected);
    });

    it("arguments that are not atoms", () => {
      const result = get_env(Type.bitstring("my_app"), Type.integer(1));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });
  });

  describe("get_env/3", () => {
    const get_env = Erlang_Application["get_env/3"];

    afterEach(() => {
      ERTS.applicationEnv.clear();
    });

    it("key set", () => {
      ERTS.applicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(123),
      );

      const result = get_env(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.atom("my_default"),
      );

      assert.deepStrictEqual(result, Type.integer(123));
    });

    it("key not set", () => {
      ERTS.applicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.integer(123),
      );

      const result = get_env(
        Type.atom("my_app"),
        Type.atom("other_key"),
        Type.atom("my_default"),
      );

      assert.deepStrictEqual(result, Type.atom("my_default"));
    });

    it("app not set", () => {
      const result = get_env(
        Type.atom("no_such_app"),
        Type.atom("my_key"),
        Type.atom("my_default"),
      );

      assert.deepStrictEqual(result, Type.atom("my_default"));
    });

    it("value is nil", () => {
      ERTS.applicationEnv.put(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.nil(),
      );

      const result = get_env(
        Type.atom("my_app"),
        Type.atom("my_key"),
        Type.atom("my_default"),
      );

      assert.deepStrictEqual(result, Type.nil());
    });

    it("arguments that are not atoms", () => {
      const result = get_env(
        Type.bitstring("my_app"),
        Type.integer(1),
        Type.atom("my_default"),
      );

      assert.deepStrictEqual(result, Type.atom("my_default"));
    });
  });

  describe("get_key/2", () => {
    const get_key = Erlang_Application["get_key/2"];

    before(() => {
      ERTS.appVersions = {my_app: "1.2.3"};
    });

    after(() => {
      ERTS.appVersions = {};
    });

    it("vsn of a known application", () => {
      const result = get_key(Type.atom("my_app"), Type.atom("vsn"));

      const expected = Type.tuple([Type.atom("ok"), Type.charlist("1.2.3")]);

      assert.deepStrictEqual(result, expected);
    });

    it("vsn of an unknown application", () => {
      const result = get_key(Type.atom("no_such_app"), Type.atom("vsn"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("vsn of an unknown application named like an Object.prototype member", () => {
      const result = get_key(Type.atom("constructor"), Type.atom("vsn"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    // The client carries each application's version and nothing else of its
    // specification, so every other key is undefined - which is what the BEAM
    // answers for a key an application doesn't define.
    it("key other than vsn", () => {
      const result = get_key(Type.atom("my_app"), Type.atom("description"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("application that is not an atom", () => {
      const result = get_key(Type.bitstring("my_app"), Type.atom("vsn"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("key that is not an atom", () => {
      const result = get_key(Type.atom("my_app"), Type.bitstring("vsn"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });
  });
});
