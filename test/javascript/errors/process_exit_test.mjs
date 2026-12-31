"use strict";

import {assert, defineRuntimeGlobals, sinon} from "../support/helpers.mjs";

import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("ProcessExit", () => {
  const reason = Type.tuple([Type.atom("shutdown"), Type.integer(1)]);

  afterEach(() => {
    sinon.restore();
  });

  it("is an error with the reason, but not a boxed one", () => {
    const error = new ProcessExit(reason);

    assert.instanceOf(error, Error);
    assert.notInstanceOf(error, HologramBoxedError);
    assert.strictEqual(error.name, "ProcessExit");
    assert.strictEqual(error.message, "** (exit) {:shutdown, 1}");
    assert.strictEqual(error.reason, reason);
  });

  describe("is()", () => {
    it("is true for a ProcessExit", () => {
      assert.isTrue(ProcessExit.is(new ProcessExit(reason)));
    });

    it("is false for another error and a value that isn't an error", () => {
      for (const value of [new Error("boom"), Type.atom("a"), null]) {
        assert.isFalse(ProcessExit.is(value));
      }
    });

    it("is false for a revoked proxy", () => {
      const {proxy, revoke} = Proxy.revocable({}, {});
      revoke();

      assert.isFalse(ProcessExit.is(proxy));
    });

    it("runs no trap of a proxy, and is false for one around a ProcessExit", () => {
      const traps = [];

      // Every trap the engine looks up is read from the handler.
      const handler = new Proxy(
        {},
        {
          get(_target, trap) {
            traps.push(trap);
          },
        },
      );

      const proxy = new Proxy(new ProcessExit(reason), handler);

      assert.isFalse(ProcessExit.is(proxy));
      assert.deepStrictEqual(traps, []);
    });
  });

  it("keeps the reason out of its enumerable properties", () => {
    assert.notInclude(Object.keys(new ProcessExit(reason)), "reason");
  });

  it("has a fixed message when the reason can't be inspected", () => {
    sinon.stub(Interpreter, "inspect").throws(new Error("boom"));

    const error = new ProcessExit(reason);

    assert.strictEqual(
      error.message,
      "** (exit) a reason that can't be inspected",
    );

    assert.strictEqual(error.reason, reason);
  });
});
