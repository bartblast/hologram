"use strict";

import {assert, defineRuntimeGlobals, sinon} from "../support/helpers.mjs";

import vm from "node:vm";

import Bitstring from "../../../assets/js/bitstring.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import HologramRuntimeError from "../../../assets/js/errors/runtime_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import JsError from "../../../assets/js/errors/js_error.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const revokedProxy = () => {
  const {proxy, revoke} = Proxy.revocable({}, {});
  revoke();

  return proxy;
};

const catchThrown = (fn) => {
  try {
    fn();
  } catch (error) {
    return error;
  }

  return assert.fail("nothing was thrown");
};

const structOf = (error) =>
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  error.value;

const fieldOf = (error, name) => Type.mapGet(structOf(error), Type.atom(name));

// The name and the message as JS values.
const textsOf = (error) => {
  const name = fieldOf(error, "name");

  return {
    name: Type.isNil(name) ? null : Bitstring.toText(name),
    message: Bitstring.toText(fieldOf(error, "message")),
  };
};

const assertOpaqueValue = (error, type, original) => {
  const value = fieldOf(error, "value");

  assert.equal(
    Type.mapGet(value, Type.atom("__struct__")),
    Type.alias("Hologram.JS.NativeValue"),
  );

  assert.equal(Type.mapGet(value, Type.atom("type")), Type.atom(type));

  const ref = Type.mapGet(value, Type.atom("value"));
  assert.isTrue(ERTS.nativeObjectRegistry.get(ref) === original);
};

describe("JsError", () => {
  describe("run()", () => {
    it("returns the function's result", () => {
      assert.equal(
        JsError.run(() => 123),
        123,
      );
    });

    it("throws the wrapped error for what the function throws", () => {
      const original = new TypeError("offline");
      let thrown;

      try {
        JsError.run(() => {
          throw original;
        });
      } catch (error) {
        thrown = error;
      }

      assert.isTrue(HologramBoxedError.isError(thrown));
      assert.deepStrictEqual(textsOf(thrown), {
        name: "TypeError",
        message: "offline",
      });
      assertOpaqueValue(thrown, "object", original);
    });

    it("throws an error of Elixir code as it is", () => {
      const original = new HologramBoxedError(Type.atom("my_reason"));
      let thrown;

      try {
        JsError.run(() => {
          throw original;
        });
      } catch (error) {
        thrown = error;
      }

      assert.strictEqual(thrown, original);
    });
  });

  describe("runRuntime()", () => {
    it("returns the function's result", () => {
      assert.equal(
        JsError.runRuntime(() => 123),
        123,
      );
    });

    it("throws on and marks an error that isn't a boxed one", () => {
      const original = new TypeError("my message");

      assert.strictEqual(
        catchThrown(() =>
          JsError.runRuntime(() => {
            throw original;
          }),
        ),
        original,
      );

      assert.strictEqual(JsError.wrap(original), original);
    });

    it("throws on a boxed error", () => {
      const original = new HologramBoxedError(Type.atom("my_reason"));

      assert.strictEqual(
        catchThrown(() =>
          JsError.runRuntime(() => {
            throw original;
          }),
        ),
        original,
      );
    });
  });

  describe("takePassedError()", () => {
    it("returns the boxed error once", () => {
      const original = new TypeError("offline");
      const error = JsError.wrap(original);
      JsError.unwrap(error);

      assert.strictEqual(JsError.takePassedError(original), error);
      assert.isNull(JsError.takePassedError(original));
    });

    it("returns null for any other value", () => {
      for (const value of [undefined, null, "my text", 1, new Error()]) {
        assert.isNull(JsError.takePassedError(value));
      }
    });
  });

  describe("unwrap()", () => {
    it("returns the very value that was thrown", () => {
      for (const original of [
        new TypeError("offline"),
        {code: 404},
        [1, "a"],
        () => 1,
        Symbol("a"),
        "my text",
        404,
        1n,
        true,
        null,
        undefined,
      ]) {
        assert.isTrue(JsError.unwrap(JsError.wrap(original)) === original);
      }
    });

    it("makes wrap() give the same boxed error back, once", () => {
      for (const original of [new TypeError("offline"), {code: 404}, () => 1]) {
        const error = JsError.wrap(original);
        JsError.unwrap(error);

        assert.strictEqual(JsError.wrap(original), error);
        assert.notStrictEqual(JsError.wrap(original), error);
      }
    });

    it("leaves a primitive to be wrapped again", () => {
      const error = JsError.wrap("my text");
      const result = JsError.wrap(JsError.unwrap(error));

      assert.notStrictEqual(result, error);
      assert.deepStrictEqual(structOf(result), structOf(error));
    });

    it("returns the value for an error that raises the struct again", () => {
      const original = {code: 404};
      const error = new HologramBoxedError(structOf(JsError.wrap(original)));

      assert.strictEqual(JsError.unwrap(error), original);
      assert.strictEqual(JsError.wrap(original), error);
    });

    it("returns the JS object of a struct that was changed", () => {
      const original = new TypeError("offline");

      const struct = Erlang_Maps["put/3"](
        Type.atom("message"),
        Type.bitstring("changed"),
        structOf(JsError.wrap(original)),
      );

      const error = new HologramBoxedError(struct);

      assert.strictEqual(JsError.unwrap(error), original);
      assert.strictEqual(JsError.wrap(original), error);
    });

    it("returns the error itself when app code built the struct", () => {
      // What null was made to earlier must not stand in for the nil here
      JsError.wrap(null);

      const error = new HologramBoxedError(
        Type.struct("Hologram.JSError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("message"), Type.bitstring("my message")],
          [Type.atom("name"), Type.nil()],
          [Type.atom("value"), Type.nil()],
        ]),
      );

      assert.strictEqual(JsError.unwrap(error), error);
    });

    it("returns any other error as it is", () => {
      const struct = structOf(JsError.wrap(new TypeError("offline")));

      for (const error of [
        new HologramBoxedError(Type.errorStruct("MyError", "my message")),
        new HologramBoxedError(Type.integer(1)),
        new HologramBoxedError(struct, Type.atom("throw")),
        new HologramBoxedError(struct, Type.atom("exit")),
        new ProcessExit(Type.atom("my_reason")),
        new TypeError("my message"),
        "my text",
        undefined,
      ]) {
        assert.strictEqual(JsError.unwrap(error), error);
      }
    });
  });

  describe("wrap()", () => {
    it("gives a boxed error of kind error with the struct", () => {
      const result = JsError.wrap("my text");

      assert.isTrue(HologramBoxedError.isError(result));

      assert.deepStrictEqual(
        structOf(result),
        Type.struct("Hologram.JSError", [
          [Type.atom("__exception__"), Type.boolean(true)],
          [Type.atom("message"), Type.bitstring("my text")],
          [Type.atom("name"), Type.nil()],
          [Type.atom("value"), Type.bitstring("my text")],
        ]),
      );
    });

    it("doesn't build the report", () => {
      const result = JsError.wrap(new TypeError("offline"));

      assert.isFalse(Object.hasOwn(result, "message"));
    });

    it("keeps the deferring flag as it was", () => {
      for (const flag of [false, true]) {
        HologramBoxedError.deferring = flag;

        try {
          JsError.wrap(revokedProxy());
          assert.equal(HologramBoxedError.deferring, flag);
        } finally {
          HologramBoxedError.deferring = false;
        }
      }
    });

    // The app's JS can keep an error that Elixir code raised in it, and let it out to the browser later.
    it("reads the value with the deferring flag off", () => {
      const flags = [];

      const readFlag = () => {
        flags.push(HologramBoxedError.deferring);

        return "my text";
      };

      class MyClass {
        get name() {
          return readFlag();
        }

        toString() {
          return readFlag();
        }
      }

      const plainObject = {
        get code() {
          return readFlag();
        },
      };

      HologramBoxedError.deferring = true;

      try {
        JsError.wrap(new MyClass());
        JsError.wrap(plainObject);
      } finally {
        HologramBoxedError.deferring = false;
      }

      assert.deepStrictEqual(flags, [false, false, false]);
    });

    it("runs every trap of a proxy with the deferring flag off", () => {
      const flags = new Set();

      const proxy = new Proxy(new Error("my message"), {
        getPrototypeOf(target) {
          flags.add(HologramBoxedError.deferring);

          return Reflect.getPrototypeOf(target);
        },
      });

      HologramBoxedError.deferring = true;

      try {
        JsError.wrap(proxy);
      } finally {
        HologramBoxedError.deferring = false;
      }

      assert.deepStrictEqual([...flags], [false]);
    });

    it("inspects the converted value with the deferring flag on", () => {
      let flag;

      const stub = sinon.stub(Interpreter, "inspect").callsFake(() => {
        flag = HologramBoxedError.deferring;

        return "my text";
      });

      try {
        JsError.wrap([1]);
      } finally {
        stub.restore();
      }

      assert.isTrue(flag);
    });

    describe("errors", () => {
      it("Error", () => {
        const original = new Error("my message");
        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: "Error",
          message: "my message",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("subclass with its own name", () => {
        class MyError extends Error {
          name = "MyError";
        }

        const original = new MyError("my message");
        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: "MyError",
          message: "my message",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("DOMException", () => {
        const original = new DOMException("my message", "AbortError");
        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: "AbortError",
          message: "my message",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("error of another realm", () => {
        const original = vm.runInNewContext('new TypeError("my message")');
        assert.isFalse(original instanceof Error);

        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: "TypeError",
          message: "my message",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("plain object with a name and a message", () => {
        const result = JsError.wrap({name: "MyError", message: "my message"});

        assert.deepStrictEqual(textsOf(result), {
          name: "MyError",
          message: "my message",
        });

        assert.deepStrictEqual(
          fieldOf(result, "value"),
          Type.map([
            [Type.bitstring("name"), Type.bitstring("MyError")],
            [Type.bitstring("message"), Type.bitstring("my message")],
          ]),
        );
      });

      it("empty message", () => {
        assert.deepStrictEqual(textsOf(JsError.wrap(new TypeError())), {
          name: "TypeError",
          message: "",
        });
      });

      it("message that isn't a string", () => {
        const original = Object.assign(new Error(), {message: 123});

        assert.deepStrictEqual(textsOf(JsError.wrap(original)), {
          name: "Error",
          message: "",
        });
      });

      it("name that isn't a string", () => {
        const original = Object.assign(new Error("my message"), {name: 123});

        assert.deepStrictEqual(textsOf(JsError.wrap(original)), {
          name: null,
          message: "my message",
        });
      });

      it("name getter that throws", () => {
        const original = Object.defineProperty(
          new Error("my message"),
          "name",
          {
            get() {
              throw new Error("my fault");
            },
          },
        );

        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "my message",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("message getter that throws", () => {
        const original = Object.defineProperty(new TypeError(), "message", {
          get() {
            throw new Error("my fault");
          },
        });

        assert.deepStrictEqual(textsOf(JsError.wrap(original)), {
          name: "TypeError",
          message: "unprintable JavaScript value",
        });
      });
    });

    describe("other values", () => {
      it("undefined", () => {
        const result = JsError.wrap(undefined);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "undefined",
        });
        assert.deepStrictEqual(
          fieldOf(result, "value"),
          Type.nativeValueStruct("undefined", Type.nil()),
        );
      });

      it("null", () => {
        const result = JsError.wrap(null);

        assert.deepStrictEqual(textsOf(result), {name: null, message: "null"});
        assert.equal(fieldOf(result, "value"), Type.nil());
      });

      it("number", () => {
        const result = JsError.wrap(404);

        assert.deepStrictEqual(textsOf(result), {name: null, message: "404"});
        assert.deepStrictEqual(fieldOf(result, "value"), Type.integer(404));
      });

      it("symbol", () => {
        const original = Symbol("my_symbol");
        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "Symbol(my_symbol)",
        });
        assertOpaqueValue(result, "symbol", original);
      });

      it("plain object", () => {
        const result = JsError.wrap({code: 404});

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: '%{"code" => 404}',
        });
        assert.deepStrictEqual(
          fieldOf(result, "value"),
          Type.map([[Type.bitstring("code"), Type.integer(404)]]),
        );
      });

      it("plain object with a message but no name", () => {
        assert.deepStrictEqual(textsOf(JsError.wrap({message: "my message"})), {
          name: null,
          message: '%{"message" => "my message"}',
        });
      });

      it("array", () => {
        const result = JsError.wrap([1, "a"]);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: '[1, "a"]',
        });
        assert.deepStrictEqual(
          fieldOf(result, "value"),
          Type.list([Type.integer(1), Type.bitstring("a")]),
        );
      });

      it("instance of a class", () => {
        class MyClass {
          toString() {
            return "my text";
          }
        }

        const original = new MyClass();
        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "my text",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("object that can't be turned into text", () => {
        class MyClass {
          toString() {
            throw new Error("my fault");
          }
        }

        const original = new MyClass();
        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "unprintable JavaScript value",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("revoked proxy", () => {
        const original = revokedProxy();
        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "unprintable JavaScript value",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("plain object with a getter that throws", () => {
        const original = {
          get code() {
            throw new Error("my fault");
          },
        };

        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "unprintable JavaScript value",
        });
        assertOpaqueValue(result, "object", original);
      });

      it("array that contains itself", () => {
        const original = [];
        original.push(original);

        const result = JsError.wrap(original);

        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "unprintable JavaScript value",
        });
        assertOpaqueValue(result, "object", original);
      });
    });

    describe("errors that aren't of the app's JS", () => {
      it("returns boxed errors of every kind as they are", () => {
        for (const kind of ["error", "exit", "throw"]) {
          const error = new HologramBoxedError(
            Type.atom("my_reason"),
            Type.atom(kind),
          );

          assert.strictEqual(JsError.wrap(error), error);
        }
      });

      it("returns the errors of the runtime as they are", () => {
        for (const error of [
          new ProcessExit(Type.atom("my_reason")),
          new HologramInterpreterError("my message"),
          new HologramRuntimeError("my message"),
        ]) {
          assert.strictEqual(JsError.wrap(error), error);
        }
      });

      it("returns a marked error as it is", () => {
        const error = new TypeError("my message");
        JsError.markRuntimeError(error);

        assert.strictEqual(JsError.wrap(error), error);
      });

      it("throws the exit signal that ended the process while the value was read", () => {
        const exit = new ProcessExit(Type.atom("my_reason"));

        const original = {
          get code() {
            throw exit;
          },
        };

        let thrown;

        try {
          JsError.wrap(original);
        } catch (error) {
          thrown = error;
        }

        assert.strictEqual(thrown, exit);
      });

      it("throws the exit signal that ended the process while the class was checked", () => {
        const exit = new ProcessExit(Type.atom("my_reason"));
        let isEnded = false;

        // Only the first check ends the process, so a lost signal isn't thrown again.
        const original = new Proxy(new Error("my message"), {
          getPrototypeOf(target) {
            if (!isEnded) {
              isEnded = true;
              throw exit;
            }

            return Reflect.getPrototypeOf(target);
          },
        });

        let thrown;

        try {
          JsError.wrap(original);
        } catch (error) {
          thrown = error;
        }

        assert.strictEqual(thrown, exit);
      });

      it("doesn't run the traps of a proxy that reading the value threw", () => {
        let isTrapRun = false;

        const proxy = new Proxy(new Error("my fault"), {
          getPrototypeOf() {
            isTrapRun = true;
            throw new ProcessExit(Type.atom("my_reason"));
          },
        });

        const original = {
          get code() {
            throw proxy;
          },
        };

        const result = JsError.wrap(original);

        assert.isFalse(isTrapRun);
        assert.deepStrictEqual(textsOf(result), {
          name: null,
          message: "unprintable JavaScript value",
        });
        assertOpaqueValue(result, "object", original);
      });
    });
  });

  describe("markRuntimeError()", () => {
    it("leaves values that can't be marked to wrap()", () => {
      for (const value of [undefined, null, "my text", 1, Symbol("a")]) {
        JsError.markRuntimeError(value);

        assert.isTrue(HologramBoxedError.is(JsError.wrap(value)));
      }
    });

    it("marks a function and a revoked proxy", () => {
      for (const value of [() => 1, revokedProxy()]) {
        JsError.markRuntimeError(value);

        assert.isTrue(JsError.wrap(value) === value);
      }
    });
  });
});
