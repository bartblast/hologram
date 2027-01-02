"use strict";

import {
  assertBoxedError,
  buildBadArityErrorMsg,
  buildUndefinedFunctionErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import {defineModule1Fixture} from "../../support/fixtures/ex_js_consistency/interpreter/module_1.mjs";

import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();
defineModule1Fixture();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/interpreter/calls_test.exs
// Always update both together.
describe("failing calls", () => {
  describe("call anonymous function", () => {
    const assertBadArity = (arity, args) => {
      const fun = clauseFunFixture(
        arity,
        [],
        contextFixture(),
        "-my_fun/1-fun-0-",
      );

      assertBoxedError(
        () => Interpreter.callAnonymousFunction(fun, args),
        "BadArityError",
        buildBadArityErrorMsg(fun, args),
      );
    };

    it("arity is invalid, called with no args", () => {
      assertBadArity(1, []);
    });

    it("arity is invalid, called with a single arg", () => {
      assertBadArity(2, [Type.integer(9)]);
    });

    it("arity is invalid, called with multiple args", () => {
      assertBadArity(1, [Type.integer(9), Type.integer(8)]);
    });
  });

  describe("call named function", () => {
    const module1 = Type.alias(
      "Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module1",
    );

    const assertUndefined = (
      module,
      functionName,
      arity,
      isModuleAvailable = true,
    ) => {
      const args = Array.from({length: arity}, (_value, i) =>
        Type.integer(i + 1),
      );

      assertBoxedError(
        () =>
          Interpreter.callNamedFunction(
            module,
            Type.atom(functionName),
            Type.list(args),
            contextFixture(),
          ),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(
          module,
          functionName,
          arity,
          isModuleAvailable,
        ),
      );
    };

    // The client leaves out the list of similar functions that the server's message has.
    it("remote private function call", () => {
      assertUndefined(module1, "my_private_fun", 2);
    });

    it("module is available, but function is undefined", () => {
      assertUndefined(module1, "undefined_function", 2);
    });

    it("module is not available", () => {
      // Other test files define it.
      delete globalThis.Elixir_MyModule;

      assertUndefined(Type.alias("MyModule"), "my_fun", 2, false);
    });

    // The client leaves out the list of similar functions that the server's message has.
    it("function with the same name and different arity is defined", () => {
      assertUndefined(module1, "my_public_fun", 3);
    });
  });
});
