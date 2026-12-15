"use strict";

import {
  assert,
  assertBoxedError,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import Erlang_Rand from "../../../assets/js/erlang/rand.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/rand_test.exs
// Always update both together.

describe("Erlang_Rand", () => {
  describe("uniform/0", () => {
    const uniform = Erlang_Rand["uniform/0"];

    it("returns a float in range [0.0, 1.0)", () => {
      const result = uniform();

      assert.isTrue(Type.isFloat(result));
      assert.isAtLeast(Type.floatToNumber(result), 0.0);
      assert.isBelow(Type.floatToNumber(result), 1.0);
    });
  });

  describe("uniform/1", () => {
    const uniform = Erlang_Rand["uniform/1"];

    it("positive integer argument returns integer between 1 and that argument", () => {
      const result = uniform(Type.integer(10));

      assert.isTrue(Type.isInteger(result));
      assert.isAtLeast(Type.integerToNumber(result), 1);
      assert.isAtMost(Type.integerToNumber(result), 10);
    });

    it("argument 1 returns 1", () => {
      const result = uniform(Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("argument above JS Number.MAX_SAFE_INTEGER returns integer between 1 and that argument", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      const max = 2n ** 64n + 1n;

      for (let i = 0; i < 100; i++) {
        const result = uniform(Type.integer(max));

        assert.isTrue(Type.isInteger(result));
        assert.isTrue(Type.integerToBigInt(result) >= 1n);
        assert.isTrue(Type.integerToBigInt(result) <= max);
      }
    });

    // The draws below are stubbed, so these tests have no Elixir counterpart.
    describe("with stubbed Math.random", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      // 2n ** 53n + 3n draws 54 bits: a 22-bit top chunk, then a 32-bit chunk.
      const max = 2n ** 53n + 3n;

      afterEach(() => {
        sinon.restore();
      });

      it("returns the exact draw for an argument above JS Number.MAX_SAFE_INTEGER", () => {
        // Top chunk 2 ** 21, low chunk 1: draw 2n ** 53n + 1n
        sinon
          .stub(Math, "random")
          .onCall(0)
          .returns(0.5)
          .onCall(1)
          .returns(1.5 / 2 ** 32);

        const result = uniform(Type.integer(max));

        assert.deepStrictEqual(result, Type.integer(2n ** 53n + 2n));
      });

      it("rejects a draw not below an argument above JS Number.MAX_SAFE_INTEGER", () => {
        // Top chunk 2 ** 21, low chunk 3: draw 2n ** 53n + 3n, rejected
        // Top chunk 0, low chunk 5: draw 5n
        sinon
          .stub(Math, "random")
          .onCall(0)
          .returns(0.5)
          .onCall(1)
          .returns(3.5 / 2 ** 32)
          .onCall(2)
          .returns(0)
          .onCall(3)
          .returns(5.5 / 2 ** 32);

        const result = uniform(Type.integer(max));

        assert.deepStrictEqual(result, Type.integer(6n));
      });
    });

    // TODO: client error message for this case is inconsistent with server error message
    it("raises FunctionClauseError if argument is a float", () => {
      const expectedMessage =
        "no function clause matching in :rand.uniform_s/2";

      assertBoxedError(
        () => uniform(Type.float(5.5)),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    // TODO: client error message for this case is inconsistent with server error message
    it("raises FunctionClauseError if argument is not a number", () => {
      const expectedMessage =
        "no function clause matching in :rand.uniform_s/2";

      assertBoxedError(
        () => uniform(Type.atom("abc")),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    // TODO: client error message for this case is inconsistent with server error message
    it("raises FunctionClauseError if argument is zero", () => {
      const expectedMessage =
        "no function clause matching in :rand.uniform_s/2";

      assertBoxedError(
        () => uniform(Type.integer(0)),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    // TODO: client error message for this case is inconsistent with server error message
    it("raises FunctionClauseError if argument is negative", () => {
      const expectedMessage =
        "no function clause matching in :rand.uniform_s/2";

      assertBoxedError(
        () => uniform(Type.integer(-5)),
        "FunctionClauseError",
        expectedMessage,
      );
    });
  });
});
