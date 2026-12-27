"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Code from "../../../assets/js/erlang/code.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/code_test.exs
// Always update both together.

describe("Erlang_Code", () => {
  describe("ensure_loaded/1", () => {
    const ensure_loaded = Erlang_Code["ensure_loaded/1"];

    it("loaded module", () => {
      const module = Type.alias("String.Chars");
      const result = ensure_loaded(module);
      const expected = Type.tuple([Type.atom("module"), module]);

      assert.deepStrictEqual(result, expected);
    });

    it("not loaded, non-existing module", () => {
      const module = Type.alias("MyModule");
      const result = ensure_loaded(module);
      const expected = Type.tuple([Type.atom("error"), Type.atom("nofile")]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the argument is not an atom", () => {
      assertBoxedError(
        () => ensure_loaded(Type.integer(1)),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":code.ensure_loaded/1", [Type.integer(1)]),
      );
    });

    it("error frame carries args", () => {
      const module = Type.integer(1);

      let caught;

      try {
        ensure_loaded(module);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: "code",
          function: "ensure_loaded",
          arityOrArgs: Type.list([module]),
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });
  });

  describe("ensure_modules_loaded/1", () => {
    const ensure_modules_loaded = Erlang_Code["ensure_modules_loaded/1"];

    const ok = Type.atom("ok");
    const module1 = Type.alias("MyModule1");
    const module2 = Type.alias("MyModule2");
    const module3 = Type.alias("MyModule3");

    function assertFunctionClauseError(arg) {
      assertBoxedError(
        () => ensure_modules_loaded(arg),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":code.ensure_modules_loaded/1", [arg]),
      );
    }

    it("empty list", () => {
      assert.deepStrictEqual(ensure_modules_loaded(Type.list()), ok);
    });

    it("loaded modules", () => {
      const modules = Type.list([
        Type.alias("String.Chars"),
        Type.atom("lists"),
      ]);

      assert.deepStrictEqual(ensure_modules_loaded(modules), ok);
    });

    it("gives each non-existing module once", () => {
      const result = ensure_modules_loaded(
        Type.list([module2, Type.atom("lists"), module1, module3, module1]),
      );

      const nofile = Type.atom("nofile");

      // The order is the client's own, OTP doesn't promise one.
      const expected = Type.tuple([
        Type.atom("error"),
        Type.list([
          Type.tuple([module3, nofile]),
          Type.tuple([module2, nofile]),
          Type.tuple([module1, nofile]),
        ]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      assertFunctionClauseError(Type.atom("lists"));
    });

    it("raises FunctionClauseError if the argument is an improper list", () => {
      assertFunctionClauseError(
        Type.improperList([Type.atom("lists"), Type.atom("maps")]),
      );
    });

    it("raises FunctionClauseError if an item is not an atom", () => {
      assertFunctionClauseError(Type.list([module1, Type.integer(1)]));
    });
  });
});
