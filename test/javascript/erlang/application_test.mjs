"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineFunctionFixture,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Application from "../../../assets/js/erlang/application.mjs";
import ERTS from "../../../assets/js/erts.mjs";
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
        MyModuleWithMetadata: {app: "my_app"},
      });

      defineFunctionFixture(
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

    it("loaded module that belongs to no application", () => {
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

    it("app is not an atom", () => {
      const result = get_env(
        Type.bitstring("elixir"),
        Type.atom("time_zone_database"),
      );

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("key is not an atom", () => {
      const result = get_env(
        Type.atom("elixir"),
        Type.bitstring("time_zone_database"),
      );

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("default :ansi_syntax_colors of :elixir", () => {
      const result = get_env(
        Type.atom("elixir"),
        Type.atom("ansi_syntax_colors"),
      );

      const expected = Type.tuple([
        Type.atom("ok"),
        Type.keywordList([
          [Type.atom("atom"), Type.atom("cyan")],
          [Type.atom("binary"), Type.atom("default_color")],
          [Type.atom("boolean"), Type.atom("magenta")],
          [Type.atom("charlist"), Type.atom("yellow")],
          [Type.atom("list"), Type.atom("default_color")],
          [Type.atom("map"), Type.atom("default_color")],
          [Type.atom("nil"), Type.atom("magenta")],
          [Type.atom("number"), Type.atom("yellow")],
          [Type.atom("string"), Type.atom("green")],
          [Type.atom("tuple"), Type.atom("default_color")],
          [Type.atom("variable"), Type.atom("light_cyan")],
          [Type.atom("call"), Type.atom("default_color")],
          [Type.atom("operator"), Type.atom("default_color")],
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("default :time_zone_database of :elixir", () => {
      const result = get_env(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
      );

      const expected = Type.tuple([
        Type.atom("ok"),
        Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
      ]);

      assert.deepStrictEqual(result, expected);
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

    it("default :time_zone_database of :elixir", () => {
      const result = get_env(
        Type.atom("elixir"),
        Type.atom("time_zone_database"),
        Type.atom("my_default"),
      );

      assert.deepStrictEqual(
        result,
        Type.alias("Calendar.UTCOnlyTimeZoneDatabase"),
      );
    });
  });

  describe("get_key/2", () => {
    const get_key = Erlang_Application["get_key/2"];

    before(() => {
      ERTS.appVersions = new Map([
        ["my_app", Type.charlist("1.2.3")],
        ["my_app_binary_version", Type.bitstring("1.2.3")],
        ["my_app_nil_version", Type.nil()],
        ["my_app_no_version", Type.list()],
      ]);
    });

    after(() => {
      ERTS.appVersions = new Map();
    });

    it("vsn of a known application", () => {
      const result = get_key(Type.atom("my_app"), Type.atom("vsn"));

      const expected = Type.tuple([Type.atom("ok"), Type.charlist("1.2.3")]);

      assert.deepStrictEqual(result, expected);
    });

    it("vsn of an application whose spec has no version", () => {
      const result = get_key(Type.atom("my_app_no_version"), Type.atom("vsn"));

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("ok"), Type.list()]),
      );
    });

    it("vsn that is a binary", () => {
      const result = get_key(
        Type.atom("my_app_binary_version"),
        Type.atom("vsn"),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("ok"), Type.bitstring("1.2.3")]),
      );
    });

    it("vsn that is nil", () => {
      const result = get_key(Type.atom("my_app_nil_version"), Type.atom("vsn"));

      assert.deepStrictEqual(result, Type.tuple([Type.atom("ok"), Type.nil()]));
    });

    it("vsn of an unknown application", () => {
      const result = get_key(Type.atom("no_such_app"), Type.atom("vsn"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("vsn of an unknown application named like an Object.prototype member", () => {
      const result = get_key(Type.atom("constructor"), Type.atom("vsn"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    // Client-only: the client has each application's version and nothing else of its specification, so
    // every other key is undefined, which is what the BEAM answers for a key that an application doesn't
    // define.
    it("key other than vsn, always undefined", () => {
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
