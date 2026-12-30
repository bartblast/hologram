"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";

defineRuntimeGlobals();

describe("HologramInterpreterError", () => {
  it("throw", () => {
    try {
      throw new HologramInterpreterError("my message");
    } catch (error) {
      assert.instanceOf(error, HologramInterpreterError);
      assert.deepStrictEqual(error.message, "my message");
    }
  });

  describe("isUnported()", () => {
    it("an error with the mark", () => {
      const error = new HologramInterpreterError("my message", {
        isUnported: true,
      });

      assert.isTrue(HologramInterpreterError.isUnported(error));
    });

    it("an error without the mark", () => {
      const error = new HologramInterpreterError("my message");

      assert.isFalse(HologramInterpreterError.isUnported(error));
    });

    it("other thrown values", () => {
      const {proxy, revoke} = Proxy.revocable({}, {});
      revoke();

      for (const value of [
        Object.assign(new Error("my message"), {isUnported: true}),
        null,
        undefined,
        proxy,
      ]) {
        assert.isFalse(HologramInterpreterError.isUnported(value));
      }
    });
  });
});
