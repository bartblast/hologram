"use strict";

import {
  assert,
  assertBoxedError,
  assertCallbackCantWaitError,
  defineRuntimeGlobals,
  sinon,
  syncFunFixture,
  waitingFunFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Module_ParallelChecker from "../../../../assets/js/elixir/module/parallel_checker.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Type from "../../../../assets/js/type.mjs";
import WaitingCall from "../../../../assets/js/erts/waiting_call.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/module/parallel_checker_test.exs
// Always update both together.

describe("Elixir_Module_ParallelChecker", () => {
  describe("verify/1", () => {
    const verify = Elixir_Module_ParallelChecker["verify/1"];

    it("returns the result of the function", () => {
      const result = Type.tuple([Type.integer(1), Type.list(), Type.nil()]);
      const fun = syncFunFixture([], () => result);

      assert.equal(verify(fun), result);
    });

    it("raises what the function raises", () => {
      const fun = syncFunFixture([], () =>
        Interpreter.raiseArgumentError("my message"),
      );

      assertBoxedError(() => verify(fun), "ArgumentError", "my message");
    });

    it("passes on a thrown value", () => {
      const error = new Error("my message");

      const fun = syncFunFixture([], () => {
        throw error;
      });

      assert.throws(() => verify(fun), error);
    });

    it("raises BadFunctionError if the argument is not a function", () => {
      assertBoxedError(
        () => verify(Type.atom("abc")),
        "BadFunctionError",
        "expected a function, got: :abc",
      );
    });

    // Client-only: nothing on the server waits like this.
    it("raises when the function waits, when it can't wait for it", () => {
      const fun = waitingFunFixture([]);

      assertCallbackCantWaitError(() => verify(fun));
    });

    // Client-only: only the scheduler gives canWait.
    it("returns the call of the function, and gives its result, with canWait", () => {
      const fun = Type.atom("my_fun");
      const result = verify(fun, true);

      assert.instanceOf(result, WaitingCall);
      assert.isNull(result.recover);

      const callFun = sinon.stub().returns("my block");

      assert.equal(result.enter({callFun}), "my block");
      sinon.assert.calledOnceWithExactly(callFun, fun, []);

      const value = Type.integer(1);

      assert.equal(result.finish(value), value);
    });
  });
});
