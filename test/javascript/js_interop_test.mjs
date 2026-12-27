"use strict";

import {
  assert,
  collectGarbage,
  defineRuntimeGlobals,
} from "./support/helpers.mjs";

import ERTS from "../../assets/js/erts.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import JsInterop from "../../assets/js/js_interop.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("JsInterop", () => {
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

      const valueKey = Type.encodeMapKey(Type.atom("value"));
      const ref = heldTerm.data[valueKey][1];

      assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), heldDate);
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

        const valueKey = Type.encodeMapKey(Type.atom("value"));
        const ref = result.data[valueKey][1];

        assert.isTrue(Type.isReference(ref));
        assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), fn);

        const expected = Type.nativeValueStruct("function", ref);

        assert.deepStrictEqual(result, expected);
      });

      it("class instance -> Hologram.JS.NativeValue struct", () => {
        class MyClass {}
        const instance = new MyClass();
        const result = JsInterop.boxActionParam(instance);

        const valueKey = Type.encodeMapKey(Type.atom("value"));
        const ref = result.data[valueKey][1];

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
});
