"use strict";

import {
  DEEP_NESTING,
  assert,
  assertBoxedError,
  collectGarbage,
  defineRuntimeGlobals,
} from "./support/helpers.mjs";

import ERTS from "../../assets/js/erts.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import JsInterop from "../../assets/js/js_interop.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("JsInterop", () => {
  describe("atomFromName()", () => {
    it("255 characters", () => {
      const name = "a".repeat(255);

      assert.equal(JsInterop.atomFromName(name), Type.atom(name));
    });

    it("raises what binary_to_atom/2 raises for 256 characters", () => {
      const name = "a".repeat(256);

      const catchError = (fun) => {
        try {
          fun();
        } catch (error) {
          return error;
        }
      };

      const error = catchError(() => JsInterop.atomFromName(name));

      const expected = catchError(() =>
        Erlang["binary_to_atom/2"](Type.bitstring(name), Type.atom("utf8")),
      );

      assert.deepStrictEqual(error.struct, expected.struct);
      assert.deepStrictEqual(error.stacktrace[0], expected.stacktrace[0]);
    });

    it("keeps the frame of the code that runs it in the stacktrace", () => {
      const frame = {
        module: "Hologram.JS",
        function: "call",
        arityOrArgs: 4,
        file: null,
        line: null,
        errorInfo: null,
      };

      let error;

      ERTS.callStack.push(frame);

      try {
        JsInterop.atomFromName("a".repeat(256));
      } catch (e) {
        error = e;
      } finally {
        ERTS.callStack.pop();
      }

      assert.equal(error.stacktrace[0].function, "binary_to_atom");
      assert.deepStrictEqual(error.stacktrace[1], frame);
    });
  });

  describe("box()", () => {
    describe("equality of native values", () => {
      const buildValueFuns = {
        function: () => () => 42,
        object: () => new Date(0),
        symbol: () => Symbol("a"),
      };

      const values = Object.entries(buildValueFuns).map(([name, build]) => [
        name,
        build(),
      ]);

      values.push(["registered symbol", Symbol.for("a")]);

      for (const [name, value] of values) {
        it(`boxes the same ${name} to equal terms`, () => {
          const term1 = JsInterop.box(value);
          const term2 = JsInterop.box(value);

          assert.isTrue(Interpreter.isStrictlyEqual(term1, term2));
          assert.equal(Type.encodeMapKey(term1), Type.encodeMapKey(term2));
        });
      }

      for (const [name, build] of Object.entries(buildValueFuns)) {
        it(`boxes different ${name}s to unequal terms`, () => {
          const term1 = JsInterop.box(build());
          const term2 = JsInterop.box(build());

          assert.isFalse(Interpreter.isStrictlyEqual(term1, term2));
          assert.notEqual(Type.encodeMapKey(term1), Type.encodeMapKey(term2));
        });
      }
    });

    it("releases the native objects whose terms are no longer in memory", async () => {
      ERTS.nativeObjectRegistry.clear();

      const heldDate = new Date();
      const heldTerm = JsInterop.box(heldDate);

      (() => {
        for (let i = 0; i < 100; i++) {
          JsInterop.box(new Date());
        }
      })();

      await collectGarbage();

      assert.equal(ERTS.nativeObjectRegistry.size, 1);

      const ref = Type.mapGet(heldTerm, Type.atom("value"));

      assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), heldDate);
    });

    it("takes a key longer than an atom can be", () => {
      const key = "a".repeat(256);
      const result = JsInterop.box({[key]: 1});
      const expected = Type.map([[Type.bitstring(key), Type.integer(1)]]);

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("boxActionParam()", () => {
    describe("delegates to box() for leaf values", () => {
      it("null -> nil", () => {
        const result = JsInterop.boxActionParam(null);
        const expected = Type.atom("nil");

        assert.deepStrictEqual(result, expected);
      });

      it("undefined -> Hologram.JS.NativeValue struct with nil value", () => {
        const result = JsInterop.boxActionParam(undefined);
        const expected = Type.nativeValueStruct("undefined", Type.nil());

        assert.deepStrictEqual(result, expected);
      });

      it("true -> atom true", () => {
        const result = JsInterop.boxActionParam(true);
        const expected = Type.atom("true");

        assert.deepStrictEqual(result, expected);
      });

      it("false -> atom false", () => {
        const result = JsInterop.boxActionParam(false);
        const expected = Type.atom("false");

        assert.deepStrictEqual(result, expected);
      });

      it("bigint -> Hologram.JS.NativeValue struct with integer value", () => {
        const result = JsInterop.boxActionParam(42n);
        const expected = Type.nativeValueStruct("bigint", Type.integer(42));

        assert.deepStrictEqual(result, expected);
      });

      it("integer -> integer", () => {
        const result = JsInterop.boxActionParam(42);
        const expected = Type.integer(42);

        assert.deepStrictEqual(result, expected);
      });

      it("negative integer -> integer", () => {
        const result = JsInterop.boxActionParam(-42);
        const expected = Type.integer(-42);

        assert.deepStrictEqual(result, expected);
      });

      it("float -> float", () => {
        const result = JsInterop.boxActionParam(3.14);
        const expected = Type.float(3.14);

        assert.deepStrictEqual(result, expected);
      });

      it("negative float -> float", () => {
        const result = JsInterop.boxActionParam(-3.14);
        const expected = Type.float(-3.14);

        assert.deepStrictEqual(result, expected);
      });

      it("0 -> integer", () => {
        const result = JsInterop.boxActionParam(0);
        const expected = Type.integer(0);

        assert.deepStrictEqual(result, expected);
      });

      it("0.0 -> integer", () => {
        const result = JsInterop.boxActionParam(0.0);
        const expected = Type.integer(0);

        assert.deepStrictEqual(result, expected);
      });

      it("+0.0 -> integer", () => {
        const result = JsInterop.boxActionParam(+0.0);
        const expected = Type.integer(0);

        assert.deepStrictEqual(result, expected);
      });

      it("-0.0 -> integer", () => {
        const result = JsInterop.boxActionParam(-0.0);
        const expected = Type.integer(0);

        assert.deepStrictEqual(result, expected);
      });

      it("NaN -> Hologram.JS.NativeValue struct with :nan value", () => {
        const result = JsInterop.boxActionParam(NaN);
        const expected = Type.nativeValueStruct("number", Type.atom("nan"));

        assert.deepStrictEqual(result, expected);
      });

      it("Infinity -> Hologram.JS.NativeValue struct with :infinity value", () => {
        const result = JsInterop.boxActionParam(Infinity);

        const expected = Type.nativeValueStruct(
          "number",
          Type.atom("infinity"),
        );

        assert.deepStrictEqual(result, expected);
      });

      it("-Infinity -> Hologram.JS.NativeValue struct with :neg_infinity value", () => {
        const result = JsInterop.boxActionParam(-Infinity);

        const expected = Type.nativeValueStruct(
          "number",
          Type.atom("neg_infinity"),
        );

        assert.deepStrictEqual(result, expected);
      });

      it("NaN nested in a plain object -> Hologram.JS.NativeValue struct in a map", () => {
        const result = JsInterop.boxActionParam({value: NaN});

        const expected = Type.map([
          [
            Type.atom("value"),
            Type.nativeValueStruct("number", Type.atom("nan")),
          ],
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("string -> bitstring", () => {
        const result = JsInterop.boxActionParam("hello");
        const expected = Type.bitstring("hello");

        assert.deepStrictEqual(result, expected);
      });

      it("empty string -> bitstring", () => {
        const result = JsInterop.boxActionParam("");
        const expected = Type.bitstring("");

        assert.deepStrictEqual(result, expected);
      });

      it("function -> Hologram.JS.NativeValue struct", () => {
        const fn = () => 42;
        const result = JsInterop.boxActionParam(fn);

        const ref = Type.mapGet(result, Type.atom("value"));

        assert.isTrue(Type.isReference(ref));
        assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), fn);

        const expected = Type.nativeValueStruct("function", ref);

        assert.deepStrictEqual(result, expected);
      });

      it("class instance -> Hologram.JS.NativeValue struct", () => {
        class MyClass {}
        const instance = new MyClass();
        const result = JsInterop.boxActionParam(instance);

        const ref = Type.mapGet(result, Type.atom("value"));

        assert.isTrue(Type.isReference(ref));
        assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), instance);

        const expected = Type.nativeValueStruct("object", ref);

        assert.deepStrictEqual(result, expected);
      });

      it("promise -> Task struct via ERTS.registerPromise", () => {
        const promise = new Promise((resolve) => resolve(42));
        const result = JsInterop.boxActionParam(promise);

        assert.isTrue(Type.isStruct(result, "Task"));
      });
    });

    describe("plain objects use atom keys", () => {
      it("plain object -> map with atom keys", () => {
        const result = JsInterop.boxActionParam({a: 1, b: "hello"});

        const expected = Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.bitstring("hello")],
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("empty object -> empty map", () => {
        const result = JsInterop.boxActionParam({});
        const expected = Type.map();

        assert.deepStrictEqual(result, expected);
      });

      it("null prototype object -> map with atom keys", () => {
        const obj = Object.create(null);
        obj.a = 1;

        const result = JsInterop.boxActionParam(obj);
        const expected = Type.map([[Type.atom("a"), Type.integer(1)]]);

        assert.deepStrictEqual(result, expected);
      });

      it("lone surrogate in a key -> U+FFFD", () => {
        const result = JsInterop.boxActionParam({"a\uD83D": 1});
        const expected = Type.map([[Type.atom("a\uFFFD"), Type.integer(1)]]);

        assert.deepStrictEqual(result, expected);
      });

      it("key of 255 characters", () => {
        const key = "a".repeat(255);
        const result = JsInterop.boxActionParam({[key]: 1});
        const expected = Type.map([[Type.atom(key), Type.integer(1)]]);

        assert.deepStrictEqual(result, expected);
      });

      it("key of 255 emoji", () => {
        const key = "😀".repeat(255);
        const result = JsInterop.boxActionParam({[key]: 1});
        const expected = Type.map([[Type.atom(key), Type.integer(1)]]);

        assert.deepStrictEqual(result, expected);
      });

      it("raises SystemLimitError for a key of 256 characters", () => {
        assertBoxedError(
          () => JsInterop.boxActionParam({["a".repeat(256)]: 1}),
          "SystemLimitError",
          "a system limit has been reached",
        );
      });
    });

    describe("arrays recurse through boxActionParam", () => {
      it("array -> list", () => {
        const result = JsInterop.boxActionParam([1, "two", true]);

        const expected = Type.list([
          Type.integer(1),
          Type.bitstring("two"),
          Type.boolean(true),
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("empty array -> empty list", () => {
        const result = JsInterop.boxActionParam([]);
        const expected = Type.list();

        assert.deepStrictEqual(result, expected);
      });

      it("nested arrays -> nested lists", () => {
        const result = JsInterop.boxActionParam([[1, 2], [3]]);

        const expected = Type.list([
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(3)]),
        ]);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("nested data structures use atom keys at every level", () => {
      it("raises SystemLimitError for a nested key of 256 characters", () => {
        assertBoxedError(
          () => JsInterop.boxActionParam({a: [{["a".repeat(256)]: 1}]}),
          "SystemLimitError",
          "a system limit has been reached",
        );
      });

      it("nested objects -> nested maps with atom keys", () => {
        const result = JsInterop.boxActionParam({a: {b: 1}});

        const expected = Type.map([
          [Type.atom("a"), Type.map([[Type.atom("b"), Type.integer(1)]])],
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("object inside array -> map with atom keys", () => {
        const result = JsInterop.boxActionParam([{a: 1}, {b: 2}]);

        const expected = Type.list([
          Type.map([[Type.atom("a"), Type.integer(1)]]),
          Type.map([[Type.atom("b"), Type.integer(2)]]),
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("array inside object -> list with atom-keyed maps", () => {
        const result = JsInterop.boxActionParam({items: [{id: 1}, {id: 2}]});

        const expected = Type.map([
          [
            Type.atom("items"),
            Type.list([
              Type.map([[Type.atom("id"), Type.integer(1)]]),
              Type.map([[Type.atom("id"), Type.integer(2)]]),
            ]),
          ],
        ]);

        assert.deepStrictEqual(result, expected);
      });
    });
  });

  describe("deeply nested values", () => {
    // How each shape wraps a value, once for each level. "mix" goes through them in turn.
    const wrappers = {
      array: (value) => [value],
      nullPrototypeObject: (value) => {
        const object = Object.create(null);
        object.a = value;

        return object;
      },
      object: (value) => ({a: value}),
    };

    const shapes = Object.keys(wrappers);

    const wrapperShape = (shape, level) =>
      shape === "mix" ? shapes[level % shapes.length] : shape;

    const deepValue = (shape, depth = DEEP_NESTING, leaf = 1) => {
      let value = leaf;

      for (let i = 0; i < depth; ++i) {
        value = wrappers[wrapperShape(shape, i)](value);
      }

      return value;
    };

    const expectedTerm = (shape, depth, keyFun) => {
      let term = Type.integer(1);

      for (let i = 0; i < depth; ++i) {
        term =
          wrapperShape(shape, i) === "array"
            ? Type.list([term])
            : Type.map([[keyFun("a"), term]]);
      }

      return term;
    };

    // Goes down the boxed term level by level, from the outside, as chai's deep equality
    // overflows the stack on it.
    const assertDeepTerm = (term, shape, keyFun) => {
      let nested = term;

      for (let i = DEEP_NESTING - 1; i >= 0; --i) {
        if (wrapperShape(shape, i) === "array") {
          assert.equal(Type.listLength(nested), 1);
          nested = Type.listHead(nested);
        } else {
          assert.equal(Type.mapSize(nested), 1);
          nested = Type.mapGet(nested, keyFun("a"));
        }
      }

      assert.deepStrictEqual(nested, Type.integer(1));
    };

    const functions = {
      box: [JsInterop.box, Type.bitstring],
      boxActionParam: [JsInterop.boxActionParam, Type.atom],
    };

    for (const [name, [fun, keyFun]] of Object.entries(functions)) {
      describe(`${name}()`, () => {
        for (const shape of [...shapes, "mix"]) {
          it(shape, () => {
            assertDeepTerm(fun(deepValue(shape)), shape, keyFun);
          });

          it(`${shape}, around the 100th level`, () => {
            for (const depth of [99, 100, 101, 102, 200, 201]) {
              assert.deepStrictEqual(
                fun(deepValue(shape, depth)),
                expectedTerm(shape, depth, keyFun),
              );
            }
          });
        }

        it("array that contains itself", () => {
          const value = [1];
          value.push([value]);

          assert.throw(() => fun(value), TypeError, "cyclic value");
        });

        it("object that contains itself, past the 100th level", () => {
          const value = {};
          value.a = deepValue("object", 150, value);

          assert.throw(() => fun(value), TypeError, "cyclic value");
        });

        // The entries of an object are read once, so the walk that starts over at the 100th level
        // goes into the objects the first run read.
        it("getter that makes new objects each time it's read", () => {
          const build = (depth) =>
            depth === 0
              ? 1
              : {
                  get a() {
                    return build(depth - 1);
                  },
                };

          assert.deepStrictEqual(
            fun(build(250)),
            expectedTerm("object", 250, keyFun),
          );
        });

        it("index getter that adds an item", () => {
          const value = [];

          Object.defineProperty(value, 0, {
            get: () => {
              value.push(2);
              return 1;
            },
            enumerable: true,
          });

          assert.deepStrictEqual(fun(value), Type.list([Type.integer(1)]));
        });

        // A Proxy can give any length, which is read the way map() reads it.
        it("array whose length isn't a whole number, shallow and past the 100th level", () => {
          const value = new Proxy([7, 8], {
            get: (target, key) => (key === "length" ? "1.5" : target[key]),
          });

          assert.deepStrictEqual(fun(value), Type.list([Type.integer(7)]));

          let deep = value;
          let expected = Type.list([Type.integer(7)]);

          for (let i = 0; i < 150; ++i) {
            deep = [deep];
            expected = Type.list([expected]);
          }

          assert.deepStrictEqual(fun(deep), expected);
        });

        it("array whose length is past what an array holds", () => {
          const value = new Proxy([], {
            get: (target, key) => (key === "length" ? Infinity : target[key]),
          });

          assert.throws(() => fun(value), RangeError, "Invalid array length");
        });

        // The items of an array are read once in the walk that starts over, so the containers it
        // cuts are the ones it boxes.
        it("index getter that makes new arrays each time it's read", () => {
          const build = (depth) => (depth === 0 ? 1 : [build(depth - 1)]);
          const value = [];

          Object.defineProperty(value, 0, {
            get: () => build(150),
            enumerable: true,
          });

          assert.deepStrictEqual(
            fun(value),
            expectedTerm("array", 151, keyFun),
          );
        });

        // Every object a value like this gives is new, so no cycle is ever found.
        it("getter that makes new objects without end", function () {
          // It goes through a million objects before it raises
          this.timeout(20_000);

          const build = () => ({
            get a() {
              return build();
            },
          });

          assert.throw(
            () => fun(build()),
            RangeError,
            "value is nested too deeply",
          );
        });

        // The run of the walk that finds the value too deep is thrown away, so the walk that
        // starts over takes what it registered.
        it("registers each promise once", () => {
          const promise = Promise.resolve(1);
          const value = [
            promise,
            promise,
            deepValue("mix", DEEP_NESTING, promise),
          ];
          const before = ERTS.promiseRegistry.size;

          const items = Type.listToArray(fun(value));

          assert.equal(ERTS.promiseRegistry.size, before + 3);

          let leaf = items[2];

          for (let i = DEEP_NESTING - 1; i >= 0; --i) {
            leaf =
              wrapperShape("mix", i) === "array"
                ? Type.listHead(leaf)
                : Type.mapGet(leaf, keyFun("a"));
          }

          const refs = [items[0], items[1], leaf].map((task) =>
            Type.mapGet(task, Type.atom("ref")),
          );

          assert.equal(new Set(refs.map(Type.encodeMapKey)).size, 3);

          for (const ref of refs) {
            assert.strictEqual(ERTS.promiseRegistry.get(ref), promise);
          }
        });

        // Taking each registration from the front of the queue moves the rest of it each time,
        // which takes far longer than the timeout.
        it("takes many registrations of one promise in linear time", function () {
          this.timeout(3_000);

          const promise = Promise.resolve(1);
          const count = 250_000;
          const value = [
            ...Array(count).fill(promise),
            deepValue("mix", DEEP_NESTING, 1),
          ];
          const before = ERTS.promiseRegistry.size;

          fun(value);

          assert.equal(ERTS.promiseRegistry.size, before + count);
        });

        // The walk gives the result of a container at every 100th level by the container, so a
        // container in two places is boxed again for the second one.
        it("gives each place of a container shared past the 100th level its own promise", () => {
          const promise = Promise.resolve(1);
          const shared = deepValue("array", 60, promise);
          const value = deepValue("array", 150, [shared, shared]);
          const before = ERTS.promiseRegistry.size;

          let pair = fun(value);

          assert.equal(ERTS.promiseRegistry.size, before + 2);

          for (let i = 0; i < 150; ++i) {
            pair = Type.listHead(pair);
          }

          const refs = Type.listToArray(pair).map((task) => {
            let leaf = task;

            for (let i = 0; i < 60; ++i) {
              leaf = Type.listHead(leaf);
            }

            return Type.mapGet(leaf, Type.atom("ref"));
          });

          assert.equal(new Set(refs.map(Type.encodeMapKey)).size, 2);

          for (const ref of refs) {
            assert.strictEqual(ERTS.promiseRegistry.get(ref), promise);
          }
        });

        it("reads each getter once and registers what it gives once", () => {
          let reads = 0;

          const withGetter = () => ({
            get a() {
              ++reads;

              return Promise.resolve(1);
            },
          });

          const value = [withGetter(), deepValue("array", 150, withGetter())];
          const before = ERTS.promiseRegistry.size;

          fun(value);

          assert.equal(reads, 2);
          assert.equal(ERTS.promiseRegistry.size, before + 2);
        });

        it("registers each native object once", () => {
          class MyClass {}
          const object = new MyClass();
          const value = [object, deepValue("array", DEEP_NESTING, object)];
          const before = ERTS.nativeObjectRegistry.size;

          const items = Type.listToArray(fun(value));

          assert.equal(ERTS.nativeObjectRegistry.size, before + 1);

          let leaf = items[1];

          for (let i = 0; i < DEEP_NESTING; ++i) {
            leaf = Type.listHead(leaf);
          }

          for (const boxed of [items[0], leaf]) {
            const ref = Type.mapGet(boxed, Type.atom("value"));
            assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), object);
          }
        });
      });
    }
  });
});
