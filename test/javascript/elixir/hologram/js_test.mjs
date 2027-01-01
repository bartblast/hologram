"use strict";

import {
  DEEP_NESTING,
  assert,
  JSDOM,
  assertBoxedError,
  buildCantWaitHereErrorMsg,
  clauseFunFixture,
  compileInScriptElement,
  compileInTestRealm,
  deepTermFixture,
  defineRuntimeGlobals,
  hideFormProperties,
  registerWebApis,
  sinon,
  syncFunFixture,
} from "../../support/helpers.mjs";

import * as Elixir_Hologram_JS from "../../../../assets/js/elixir/hologram/js.mjs";
import {
  resolveBinding,
  unbox,
} from "../../../../assets/js/elixir/hologram/js.mjs";

import {box} from "../../../../assets/js/js_interop.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import CallStack from "../../../../assets/js/erts/call_stack.mjs";
import ERTS from "../../../../assets/js/erts.mjs";
import ElementRefRegistry from "../../../../assets/js/element_ref_registry.mjs";
import * as Elixir_Task from "../../../../assets/js/elixir/task.mjs";
import HologramBoxedError from "../../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import JsError from "../../../../assets/js/errors/js_error.mjs";
import NodeTable from "../../../../assets/js/erts/node_table.mjs";
import Scheduler from "../../../../assets/js/erts/scheduler.mjs";
import ScriptEvaluator from "../../../../assets/js/script_evaluator.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

// Client-only: it calls JavaScript, which the server doesn't run.
describe("Elixir_Hologram_JS", () => {
  describe("box()", () => {
    describe("nullish", () => {
      it("null -> atom nil", () => {
        assert.deepStrictEqual(box(null), Type.atom("nil"));
      });

      it("undefined -> Hologram.JS.NativeValue struct with nil value", () => {
        const result = box(undefined);
        const expected = Type.nativeValueStruct("undefined", Type.nil());

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("boolean", () => {
      it("true -> atom true", () => {
        assert.deepStrictEqual(box(true), Type.atom("true"));
      });

      it("false -> atom false", () => {
        assert.deepStrictEqual(box(false), Type.atom("false"));
      });
    });

    describe("number", () => {
      it("bigint -> Hologram.JS.NativeValue struct with integer value", () => {
        const result = box(42n);
        const expected = Type.nativeValueStruct("bigint", Type.integer(42));

        assert.deepStrictEqual(result, expected);
      });

      it("integer number -> integer", () => {
        assert.deepStrictEqual(box(42), Type.integer(42));
      });

      it("negative integer number -> integer", () => {
        assert.deepStrictEqual(box(-42), Type.integer(-42));
      });

      it("float number -> float", () => {
        assert.deepStrictEqual(box(3.14), Type.float(3.14));
      });

      it("negative float number -> float", () => {
        assert.deepStrictEqual(box(-3.14), Type.float(-3.14));
      });

      it("0 -> integer", () => {
        assert.deepStrictEqual(box(0), Type.integer(0));
      });

      it("0.0 -> integer", () => {
        assert.deepStrictEqual(box(0.0), Type.integer(0));
      });

      it("+0.0 -> integer", () => {
        assert.deepStrictEqual(box(+0.0), Type.integer(0));
      });

      it("-0.0 -> integer", () => {
        assert.deepStrictEqual(box(-0.0), Type.integer(0));
      });

      it("NaN -> Hologram.JS.NativeValue struct with :nan value", () => {
        const expected = Type.nativeValueStruct("number", Type.atom("nan"));

        assert.deepStrictEqual(box(NaN), expected);
      });

      it("Infinity -> Hologram.JS.NativeValue struct with :infinity value", () => {
        const expected = Type.nativeValueStruct(
          "number",
          Type.atom("infinity"),
        );

        assert.deepStrictEqual(box(Infinity), expected);
      });

      it("-Infinity -> Hologram.JS.NativeValue struct with :neg_infinity value", () => {
        const expected = Type.nativeValueStruct(
          "number",
          Type.atom("neg_infinity"),
        );

        assert.deepStrictEqual(box(-Infinity), expected);
      });
    });

    describe("string", () => {
      it("string -> bitstring", () => {
        assert.deepStrictEqual(box("hello"), Type.bitstring("hello"));
      });

      it("empty string -> bitstring", () => {
        assert.deepStrictEqual(box(""), Type.bitstring(""));
      });
    });

    describe("array", () => {
      it("array -> list", () => {
        const result = box([1, "two", true]);

        const expected = Type.list([
          Type.integer(1),
          Type.bitstring("two"),
          Type.boolean(true),
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("empty array -> empty list", () => {
        assert.deepStrictEqual(box([]), Type.list());
      });

      it("nested arrays -> nested lists", () => {
        const result = box([[1, 2], [3]]);

        const expected = Type.list([
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(3)]),
        ]);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("plain object", () => {
      it("plain object -> map", () => {
        const result = box({a: 1, b: "hello"});

        const expected = Type.map([
          [Type.bitstring("a"), Type.integer(1)],
          [Type.bitstring("b"), Type.bitstring("hello")],
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("empty object -> empty map", () => {
        assert.deepStrictEqual(box({}), Type.map());
      });

      it("nested plain objects -> nested maps", () => {
        const result = box({a: {b: 1}});

        const expected = Type.map([
          [
            Type.bitstring("a"),
            Type.map([[Type.bitstring("b"), Type.integer(1)]]),
          ],
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("null prototype object -> map", () => {
        const obj = Object.create(null);
        obj.a = 1;

        const result = box(obj);

        const expected = Type.map([[Type.bitstring("a"), Type.integer(1)]]);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("promise", () => {
      it("promise -> Task struct via ERTS.registerPromise", () => {
        const promise = new Promise((resolve) => resolve(42));
        const result = box(promise);

        assert.isTrue(Type.isStruct(result, "Task"));
      });
    });

    describe("native object", () => {
      it("function -> Hologram.JS.NativeValue struct", () => {
        const fn = () => 42;
        const result = box(fn);

        const ref = Type.mapGet(result, Type.atom("value"));

        assert.isTrue(Type.isReference(ref));
        assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), fn);

        const expected = Type.nativeValueStruct("function", ref);

        assert.deepStrictEqual(result, expected);
      });

      it("class instance -> Hologram.JS.NativeValue struct", () => {
        class MyClass {}
        const instance = new MyClass();
        const result = box(instance);

        const ref = Type.mapGet(result, Type.atom("value"));

        assert.isTrue(Type.isReference(ref));
        assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), instance);

        const expected = Type.nativeValueStruct("object", ref);

        assert.deepStrictEqual(result, expected);
      });
    });
  });

  describe("resolveBinding()", () => {
    beforeEach(() => {
      delete globalThis.Elixir_TestModule1;
      delete globalThis.Elixir_TestModule2;
      delete globalThis.__testObj__;
    });

    it("resolves from module's JS bindings when receiver is an atom", () => {
      class Chart {
        render() {}
      }

      Interpreter.defineManuallyPortedFunction(
        "TestModule1",
        "dummy/0",
        "public",
        () => {},
      );

      const moduleProxy = Interpreter.moduleProxy(Type.alias("TestModule1"));
      moduleProxy.__jsBindings__.set("MyChart", Chart);

      const result = resolveBinding(
        Type.atom("MyChart"),
        Type.alias("TestModule1"),
      );

      assert.strictEqual(result, Chart);
    });

    it("falls back to globalThis when not in bindings", () => {
      globalThis.__testObj__ = {x: 42};

      Interpreter.defineManuallyPortedFunction(
        "TestModule2",
        "dummy/0",
        "public",
        () => {},
      );

      const result = resolveBinding(
        Type.atom("__testObj__"),
        Type.alias("TestModule2"),
      );

      assert.strictEqual(result, globalThis.__testObj__);
    });

    it("preserves binding whose value is undefined", () => {
      Interpreter.defineManuallyPortedFunction(
        "TestModule1",
        "dummy/0",
        "public",
        () => {},
      );

      const moduleProxy = Interpreter.moduleProxy(Type.alias("TestModule1"));
      moduleProxy.__jsBindings__.set("Foo", undefined);

      globalThis.Foo = {shouldNotReach: true};

      const result = resolveBinding(
        Type.atom("Foo"),
        Type.alias("TestModule1"),
      );

      assert.strictEqual(result, undefined);

      delete globalThis.Foo;
    });

    it("preserves binding whose value is null", () => {
      Interpreter.defineManuallyPortedFunction(
        "TestModule1",
        "dummy/0",
        "public",
        () => {},
      );

      const moduleProxy = Interpreter.moduleProxy(Type.alias("TestModule1"));
      moduleProxy.__jsBindings__.set("Bar", null);

      globalThis.Bar = {shouldNotReach: true};

      const result = resolveBinding(
        Type.atom("Bar"),
        Type.alias("TestModule1"),
      );

      assert.strictEqual(result, null);

      delete globalThis.Bar;
    });

    it("unboxes Hologram.JS.NativeValue struct from registry", () => {
      class MyClass {}
      const instance = new MyClass();
      const boxedValue = box(instance);

      const result = resolveBinding(boxedValue, Type.alias("Unused"));

      assert.strictEqual(result, instance);
    });

    it("resolves nil to null", () => {
      const result = resolveBinding(Type.nil(), Type.alias("Unused"));

      assert.isNull(result);
    });

    it("unboxes other receiver types", () => {
      const result = resolveBinding(Type.integer(42), Type.alias("Unused"));

      assert.strictEqual(result, 42);
    });

    it("raises when the name is neither a binding nor a global", () => {
      Interpreter.defineManuallyPortedFunction(
        "TestModule2",
        "dummy/0",
        "public",
        () => {},
      );

      const expectedMessage =
        'there is no JS binding or global named "__missingBinding__" in scope in TestModule2 (is a js_import declaration missing, or does this browser not have it?)';

      assertBoxedError(
        () =>
          resolveBinding(
            Type.atom("__missingBinding__"),
            Type.alias("TestModule2"),
          ),
        "Hologram.MisuseError",
        expectedMessage,
      );
    });

    it("resolves a global whose value is undefined", () => {
      globalThis.__testUndefinedGlobal__ = undefined;

      Interpreter.defineManuallyPortedFunction(
        "TestModule2",
        "dummy/0",
        "public",
        () => {},
      );

      const result = resolveBinding(
        Type.atom("__testUndefinedGlobal__"),
        Type.alias("TestModule2"),
      );

      assert.isUndefined(result);

      delete globalThis.__testUndefinedGlobal__;
    });
  });

  describe("unbox()", () => {
    const callerModule = Type.alias("UnboxTestModule");

    beforeEach(() => {
      delete globalThis.Elixir_UnboxTestModule;

      Interpreter.defineManuallyPortedFunction(
        "UnboxTestModule",
        "dummy/0",
        "public",
        () => {},
      );
    });

    describe("anonymous_function", () => {
      it("wraps anonymous function into a callable JS function", () => {
        const context = Interpreter.buildContext({module: "UnboxTestModule"});

        // fn x -> x end (identity function)
        const fun = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("x")],
              guards: [],
              body: (context) => {
                return context.vars.x;
              },
            },
          ],
          context,
        );

        const jsFunc = unbox(fun, callerModule);

        assert.isFunction(jsFunc);
        assert.strictEqual(jsFunc(42), 42);
      });

      it("handles multi-arity functions", () => {
        const context = Interpreter.buildContext({module: "UnboxTestModule"});

        // fn a, b -> {a, b} end
        const fun = clauseFunFixture(
          2,
          [
            {
              params: (_context) => [
                Type.variablePattern("a"),
                Type.variablePattern("b"),
              ],
              guards: [],
              body: (context) => {
                return Type.tuple([context.vars.a, context.vars.b]);
              },
            },
          ],
          context,
        );

        const jsFunc = unbox(fun, callerModule);

        assert.deepStrictEqual(jsFunc(3, 4), [3, 4]);
      });

      it("ignores extra JS arguments beyond the function arity", () => {
        const context = Interpreter.buildContext({module: "UnboxTestModule"});

        // fn x -> x end (arity 1, like a callback passed to Array.map)
        const fun = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("x")],
              guards: [],
              body: (context) => {
                return context.vars.x;
              },
            },
          ],
          context,
        );

        const jsFunc = unbox(fun, callerModule);

        // Array.map passes (element, index, array) — extra args should be ignored
        assert.strictEqual(jsFunc(5, 0, [5, 10, 15]), 5);
      });

      it("boxes a NaN argument as a Hologram.JS.NativeValue struct", () => {
        const context = Interpreter.buildContext({module: "UnboxTestModule"});

        // fn x -> x == %Hologram.JS.NativeValue{type: :number, value: :nan} end
        const fun = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("x")],
              guards: [],
              body: (context) => {
                return Type.boolean(
                  Interpreter.isStrictlyEqual(
                    context.vars.x,
                    Type.nativeValueStruct("number", Type.atom("nan")),
                  ),
                );
              },
            },
          ],
          context,
        );

        const jsFunc = unbox(fun, callerModule);

        assert.isTrue(jsFunc(NaN));
      });

      describe("the origin", () => {
        const makerOrigin = {epoch: 1, actorKeyChanges: 0};
        const laterOrigin = {epoch: 2, actorKeyChanges: 3};

        // Makes a JS function that returns the origin it's called with and the one of a process
        // spawned in it.
        const makeSeer = () => {
          const seen = {};

          const jsFunc = unbox(
            syncFunFixture([], () => {
              seen.own = Scheduler.current().origin;
              seen.spawned = Scheduler.spawn(
                () => Scheduler.state.stack.pop(),
                [],
              ).origin;

              return Type.nil();
            }),
            callerModule,
          );

          return () => {
            jsFunc();
            return seen;
          };
        };

        beforeEach(() => {
          Scheduler.reset();
          ERTS.scheduler = Scheduler;
          ERTS.pageOrigin = () => laterOrigin;
        });

        afterEach(() => {
          Scheduler.reset();
          ERTS.scheduler = null;
          ERTS.pageOrigin = null;
        });

        it("is the one of the process that made the function, when JS calls it later", () => {
          const see = Scheduler.start(makeSeer, [], {origin: makerOrigin});

          assert.deepStrictEqual(see(), {
            own: makerOrigin,
            spawned: makerOrigin,
          });

          assert.isUndefined(Scheduler.current().origin);
        });

        it("is the one of the process that made the function, when another process calls it", () => {
          const see = Scheduler.start(makeSeer, [], {origin: makerOrigin});

          const [seen, after] = Scheduler.start(
            () => [see(), Scheduler.current().origin],
            [],
            {origin: laterOrigin},
          );

          assert.deepStrictEqual(seen, {
            own: makerOrigin,
            spawned: makerOrigin,
          });

          assert.strictEqual(after, laterOrigin);
        });

        it("is the page's as the function was made, when no process made it", () => {
          ERTS.pageOrigin = () => makerOrigin;
          const see = makeSeer();
          ERTS.pageOrigin = () => laterOrigin;

          assert.deepStrictEqual(see(), {
            own: makerOrigin,
            spawned: makerOrigin,
          });
        });

        it("is none when the process that made the function has none", () => {
          const see = Scheduler.start(makeSeer, [], {origin: null});

          assert.deepStrictEqual(see(), {own: null, spawned: null});
        });

        it("is the outer function's for a function it returns, when JS calls both later", () => {
          const makeOuter = () =>
            unbox(
              syncFunFixture([], () =>
                syncFunFixture([], () => {
                  seenByInner = Scheduler.current().origin;
                  return Type.nil();
                }),
              ),
              callerModule,
            );

          let seenByInner;
          const outer = Scheduler.start(makeOuter, [], {origin: makerOrigin});

          const inner = outer();
          inner();

          assert.strictEqual(seenByInner, makerOrigin);
        });
      });

      describe("a function that waits", () => {
        const place = "a callback JavaScript calls";

        // A function that can pause, as Scheduler.start() takes it.
        const pausable = (entry) =>
          Object.assign(() => assert.fail("made a plain call"), {entry});

        beforeEach(() => {
          ERTS.scheduler = Scheduler;
          globalThis.Elixir_Task = {...Elixir_Task};
        });

        afterEach(() => {
          ERTS.promiseRegistry.clear();
          ERTS.scheduler = null;
          delete globalThis.Elixir_Task;
        });

        it("raises an error that names the callback, and the task can still be awaited", async () => {
          const task = ERTS.registerPromise(Promise.resolve(42));

          const jsFunc = unbox(
            syncFunFixture([], () =>
              Scheduler.callEntry(Scheduler.awaitTask, [task]),
            ),
            callerModule,
          );

          const awaitAfterCallback = pausable(() => {
            assertBoxedError(
              jsFunc,
              "Hologram.MisuseError",
              buildCantWaitHereErrorMsg(
                "await a task with Task.await/1",
                place,
              ),
            );

            Scheduler.state.x[0] = task;

            return Scheduler.awaitTask;
          });

          assert.deepStrictEqual(
            await Scheduler.start(awaitAfterCallback, []),
            Type.integer(42),
          );
        });

        it("raises an error that names the callback for a wait for a message", () => {
          const jsFunc = unbox(
            syncFunFixture([], () => Scheduler.waitForMessage(null)),
            callerModule,
          );

          assertBoxedError(
            jsFunc,
            "Hologram.MisuseError",
            buildCantWaitHereErrorMsg("wait for a message", place),
          );
        });
      });
    });

    describe("atom", () => {
      it("atom true -> true", () => {
        assert.strictEqual(unbox(Type.atom("true"), callerModule), true);
      });

      it("atom false -> false", () => {
        assert.strictEqual(unbox(Type.atom("false"), callerModule), false);
      });

      it("atom nil -> null", () => {
        assert.strictEqual(unbox(Type.atom("nil"), callerModule), null);
      });

      it("atom resolves to module binding", () => {
        class Chart {}

        const moduleProxy = Interpreter.moduleProxy(callerModule);
        moduleProxy.__jsBindings__.set("MyChart", Chart);

        assert.strictEqual(unbox(Type.atom("MyChart"), callerModule), Chart);
      });

      it("atom preserves binding whose value is undefined", () => {
        const moduleProxy = Interpreter.moduleProxy(callerModule);
        moduleProxy.__jsBindings__.set("Undef", undefined);

        const result = unbox(Type.atom("Undef"), callerModule);

        assert.strictEqual(result, undefined);
      });

      it("atom preserves binding whose value is null", () => {
        const moduleProxy = Interpreter.moduleProxy(callerModule);
        moduleProxy.__jsBindings__.set("Nul", null);

        const result = unbox(Type.atom("Nul"), callerModule);

        assert.strictEqual(result, null);
      });

      it("atom resolves to globalThis property when not in bindings", () => {
        const result = unbox(Type.atom("Math"), callerModule);

        assert.strictEqual(result, Math);
      });

      it("atom preserves globalThis property whose value is null", () => {
        globalThis.__testNull__ = null;

        const result = unbox(Type.atom("__testNull__"), callerModule);

        assert.strictEqual(result, null);

        delete globalThis.__testNull__;
      });

      it("atom preserves globalThis property whose value is undefined", () => {
        globalThis.__testUndef__ = undefined;

        const result = unbox(Type.atom("__testUndef__"), callerModule);

        assert.strictEqual(result, undefined);

        delete globalThis.__testUndef__;
      });

      it("atom falls back to string when not in bindings or globalThis", () => {
        const result = unbox(Type.atom("nonexistent"), callerModule);

        assert.strictEqual(result, "nonexistent");
      });
    });

    describe("bitstring", () => {
      it("bitstring -> string", () => {
        assert.strictEqual(
          unbox(Type.bitstring("hello"), callerModule),
          "hello",
        );
      });

      it("empty bitstring -> empty string", () => {
        assert.strictEqual(unbox(Type.bitstring(""), callerModule), "");
      });
    });

    describe("float", () => {
      it("float -> number", () => {
        assert.strictEqual(unbox(Type.float(3.14), callerModule), 3.14);
      });

      it("negative float -> negative number", () => {
        assert.strictEqual(unbox(Type.float(-3.14), callerModule), -3.14);
      });
    });

    describe("integer", () => {
      it("safe integer -> number", () => {
        assert.strictEqual(unbox(Type.integer(42), callerModule), 42);
      });

      it("negative safe integer -> number", () => {
        assert.strictEqual(unbox(Type.integer(-42), callerModule), -42);
      });

      it("0 -> number 0", () => {
        assert.strictEqual(unbox(Type.integer(0), callerModule), 0);
      });

      it("MAX_SAFE_INTEGER -> number", () => {
        assert.strictEqual(
          unbox(Type.integer(9_007_199_254_740_991), callerModule),
          9_007_199_254_740_991,
        );
      });

      it("above MAX_SAFE_INTEGER -> bigint", () => {
        assert.strictEqual(
          unbox(Type.integer(9_007_199_254_740_992n), callerModule),
          9_007_199_254_740_992n,
        );
      });

      it("MIN_SAFE_INTEGER -> number", () => {
        assert.strictEqual(
          unbox(Type.integer(-9_007_199_254_740_991), callerModule),
          -9_007_199_254_740_991,
        );
      });

      it("below MIN_SAFE_INTEGER -> bigint", () => {
        assert.strictEqual(
          unbox(Type.integer(-9_007_199_254_740_992n), callerModule),
          -9_007_199_254_740_992n,
        );
      });
    });

    describe("list", () => {
      it("list -> array", () => {
        const term = Type.list([
          Type.integer(1),
          Type.bitstring("two"),
          Type.atom("true"),
        ]);

        assert.deepStrictEqual(unbox(term, callerModule), [1, "two", true]);
      });

      it("empty list -> empty array", () => {
        assert.deepStrictEqual(unbox(Type.list(), callerModule), []);
      });

      it("nested lists -> nested arrays", () => {
        const term = Type.list([
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(3)]),
        ]);

        assert.deepStrictEqual(unbox(term, callerModule), [[1, 2], [3]]);
      });
    });

    describe("map", () => {
      it("map -> plain object", () => {
        const term = Type.map([
          [Type.bitstring("a"), Type.integer(1)],
          [Type.bitstring("b"), Type.bitstring("hello")],
        ]);

        assert.deepStrictEqual(unbox(term, callerModule), {a: 1, b: "hello"});
      });

      it("empty map -> empty object", () => {
        assert.deepStrictEqual(unbox(Type.map(), callerModule), {});
      });

      it("atom keys -> string keys", () => {
        const term = Type.map([[Type.atom("name"), Type.bitstring("Alice")]]);

        assert.deepStrictEqual(unbox(term, callerModule), {name: "Alice"});
      });

      it("nested maps -> nested objects", () => {
        const term = Type.map([
          [
            Type.bitstring("a"),
            Type.map([[Type.bitstring("b"), Type.integer(1)]]),
          ],
        ]);

        assert.deepStrictEqual(unbox(term, callerModule), {a: {b: 1}});
      });

      it("handles __proto__ key as a data property", () => {
        const term = Type.map([
          [Type.bitstring("__proto__"), Type.bitstring("not a prototype")],
          [Type.bitstring("a"), Type.integer(1)],
        ]);

        const result = unbox(term, callerModule);

        assert.strictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          Object.getOwnPropertyDescriptor(result, "__proto__").value,
          "not a prototype",
        );

        assert.strictEqual(result.a, 1);
        assert.isNotNull(Object.getPrototypeOf(result));
      });
    });

    describe("tuple", () => {
      it("tuple -> array", () => {
        const term = Type.tuple([Type.integer(1), Type.bitstring("two")]);

        assert.deepStrictEqual(unbox(term, callerModule), [1, "two"]);
      });

      it("empty tuple -> empty array", () => {
        assert.deepStrictEqual(unbox(Type.tuple(), callerModule), []);
      });

      it("nested tuples -> nested arrays", () => {
        const term = Type.tuple([
          Type.tuple([Type.integer(1), Type.integer(2)]),
          Type.tuple([Type.integer(3)]),
        ]);

        assert.deepStrictEqual(unbox(term, callerModule), [[1, 2], [3]]);
      });
    });

    describe("Hologram.JS.NativeValue struct", () => {
      it("bigint -> bigint", () => {
        const nativeBigInt = 42n;
        const boxedValue = box(nativeBigInt);
        const result = unbox(boxedValue, callerModule);

        assert.strictEqual(result, nativeBigInt);
      });

      it("number :infinity -> Infinity", () => {
        const term = Type.nativeValueStruct("number", Type.atom("infinity"));

        assert.strictEqual(unbox(term, callerModule), Infinity);
      });

      it("number :nan -> NaN", () => {
        const term = Type.nativeValueStruct("number", Type.atom("nan"));

        assert.isNaN(unbox(term, callerModule));
      });

      it("number :neg_infinity -> -Infinity", () => {
        const term = Type.nativeValueStruct(
          "number",
          Type.atom("neg_infinity"),
        );

        assert.strictEqual(unbox(term, callerModule), -Infinity);
      });

      it("function -> function", () => {
        const nativeFunction = () => 42;
        const boxedValue = box(nativeFunction);
        const result = unbox(boxedValue, callerModule);

        assert.strictEqual(result, nativeFunction);
      });

      it("object -> object", () => {
        class MyClass {}
        const nativeObject = new MyClass();
        const boxedValue = box(nativeObject);
        const result = unbox(boxedValue, callerModule);

        assert.strictEqual(result, nativeObject);
      });

      it("symbol -> symbol", () => {
        const nativeSymbol = Symbol("test");
        const boxedValue = box(nativeSymbol);
        const result = unbox(boxedValue, callerModule);

        assert.strictEqual(result, nativeSymbol);
      });

      it("undefined -> undefined", () => {
        const nativeUndefinedValue = undefined;
        const boxedValue = box(nativeUndefinedValue);
        const result = unbox(boxedValue, callerModule);

        assert.strictEqual(result, nativeUndefinedValue);
      });
    });

    describe("default", () => {
      it("unknown type -> pass through", () => {
        const pid = Type.pid("nonode@nohost", [0, 0, 1]);

        assert.deepStrictEqual(unbox(pid, callerModule), pid);
      });
    });

    describe("deeply nested terms", () => {
      // The shapes unbox() goes into, with the JS value one level of each gives around the nested
      // one's. "mix" goes through them in turn.
      const wrappers = {
        improperList: (value) => [value, 1],
        list: (value) => [value],
        mapValue: (value) => ({a: value}),
        tuple: (value) => [value],
      };

      const shapes = Object.keys(wrappers);

      const deepTerm = (shape, depth) => {
        if (shape !== "mix") {
          return deepTermFixture(shape, {depth});
        }

        let term = Type.integer(1);

        for (let i = 0; i < depth; ++i) {
          term = deepTermFixture(shapes[i % shapes.length], {
            depth: 1,
            leaf: term,
          });
        }

        return term;
      };

      const expectedValue = (shape, depth) => {
        let value = 1;

        for (let i = 0; i < depth; ++i) {
          const wrapperShape =
            shape === "mix" ? shapes[i % shapes.length] : shape;
          value = wrappers[wrapperShape](value);
        }

        return value;
      };

      // Goes down the unboxed value level by level, from the outside, as chai's deep equality
      // overflows the stack on it.
      const assertDeepValue = (value, shape) => {
        let nested = value;

        for (let i = DEEP_NESTING - 1; i >= 0; --i) {
          const wrapperShape =
            shape === "mix" ? shapes[i % shapes.length] : shape;
          const level = wrappers[wrapperShape](null);

          if (Array.isArray(level)) {
            assert.isTrue(Array.isArray(nested));
            assert.equal(nested.length, level.length);
            if (level.length === 2) assert.equal(nested[1], 1);

            nested = nested[0];
          } else {
            assert.deepEqual(Object.keys(nested), ["a"]);
            nested = nested.a;
          }
        }

        assert.equal(nested, 1);
      };

      for (const shape of [...shapes, "mix"]) {
        it(shape, () => {
          assertDeepValue(
            unbox(deepTerm(shape, DEEP_NESTING), callerModule),
            shape,
          );
        });

        it(`${shape}, around the 100th level`, () => {
          for (const depth of [99, 100, 101, 102, 200, 201]) {
            assert.deepStrictEqual(
              unbox(deepTerm(shape, depth), callerModule),
              expectedValue(shape, depth),
            );
          }
        });
      }

      it("map key", () => {
        const term = deepTermFixture("mapKey");

        assert.deepStrictEqual(unbox(term, callerModule), {
          "[object Object]": 1,
        });
      });

      it("native record", () => {
        const term = deepTermFixture("nativeRecord");

        assert.strictEqual(unbox(term, callerModule), term);
      });

      // An array is a property key as the text join(",") gives, which goes into nested arrays by
      // plain recursion.
      describe("list or tuple as a map key", () => {
        it("nested deeper than the JS stack allows", () => {
          const key = deepTermFixture("list", {leaf: Type.integer(7)});
          const term = Type.map([[key, Type.integer(1)]]);

          assert.deepStrictEqual(unbox(term, callerModule), {7: 1});
        });

        it("with nil and nested lists and tuples", () => {
          const key = Type.tuple([
            Type.atom("nil"),
            Type.list([Type.integer(1), Type.atom("nil"), Type.list()]),
            Type.tuple([Type.tuple([Type.bitstring("a")]), Type.integer(2)]),
            Type.float(1.5),
          ]);

          const term = Type.map([[key, Type.integer(1)]]);
          const expectedKey = String([null, [1, null, []], [["a"], 2], 1.5]);

          assert.equal(expectedKey, ",1,,,a,2,1.5");
          assert.deepStrictEqual(unbox(term, callerModule), {[expectedKey]: 1});
        });

        // join() reads the length once, before the items. Each read past the first item is counted,
        // so reading on until the item index meets the new length stops with an error.
        it("with an imported array that an item getter empties", () => {
          let reads = 0;

          const imported = new Proxy(["x", "y"], {
            get(target, key, receiver) {
              if (key === "0") {
                target.length = 0;
                return "x";
              }

              if (
                typeof key === "string" &&
                /^\d+$/.test(key) &&
                ++reads > 10
              ) {
                throw new Error("read past the length");
              }

              return Reflect.get(target, key, receiver);
            },
          });

          const nativeValue = Type.nativeValueStruct(
            "object",
            ERTS.registerNativeObject(imported),
          );

          const term = Type.map([[Type.tuple([nativeValue]), Type.integer(1)]]);

          assert.deepStrictEqual(unbox(term, callerModule), {"x,": 1});
        });

        // join() turns the length into a whole number from 0 up. Reading on past it stops with an
        // error.
        it("with an imported array whose length isn't a number", () => {
          const imported = (length) => {
            const nativeValue = Type.nativeValueStruct(
              "object",
              ERTS.registerNativeObject(
                new Proxy([7, 8], {
                  get(target, key, receiver) {
                    if (key === "length") return length;

                    if (
                      typeof key === "string" &&
                      /^\d+$/.test(key) &&
                      key > 9
                    ) {
                      throw new Error("read past the length");
                    }

                    return Reflect.get(target, key, receiver);
                  },
                }),
              ),
            );

            return Type.tuple([Type.bitstring("x"), nativeValue]);
          };

          const term = Type.map([
            [imported(undefined), Type.integer(1)],
            [imported("2.5"), Type.integer(2)],
          ]);

          assert.deepStrictEqual(unbox(term, callerModule), {
            "x,": 1,
            "x,7,8": 2,
          });
        });

        it("with an imported array that has its own join()", () => {
          const imported = [7];
          imported.join = () => "custom";

          const nativeValue = Type.nativeValueStruct(
            "object",
            ERTS.registerNativeObject(imported),
          );

          const term = Type.map([
            [nativeValue, Type.integer(1)],
            [Type.tuple([Type.integer(2), nativeValue]), Type.integer(3)],
          ]);

          assert.deepStrictEqual(unbox(term, callerModule), {
            custom: 1,
            "2,custom": 3,
          });
        });
      });

      it("the same nested term in two places, past the 100th level", () => {
        const shared = deepTermFixture("tuple", {depth: 150});
        const term = Type.list([shared, shared]);
        const result = unbox(term, callerModule);

        assert.deepStrictEqual(result[0], expectedValue("tuple", 150));
        assert.deepStrictEqual(result[1], expectedValue("tuple", 150));

        // Each place gets its own JS value, so changing one doesn't change the other
        let first = result[0];
        let second = result[1];

        for (let i = 0; i < 150; ++i) {
          assert.notStrictEqual(first, second);
          first = first[0];
          second = second[0];
        }
      });
    });
  });

  describe("ported functions", () => {
    describe("call/4", () => {
      const call = Elixir_Hologram_JS["call/4"];
      let moduleProxy;

      beforeEach(() => {
        delete globalThis.Elixir_CallTestModule;

        Interpreter.defineManuallyPortedFunction(
          "CallTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        moduleProxy = Interpreter.moduleProxy(Type.alias("CallTestModule"));
      });

      it("calls method on receiver with unboxed args and boxes result", () => {
        const mathHelpers = {add: (a, b) => a + b};
        moduleProxy.__jsBindings__.set("helpers", mathHelpers);

        const result = call(
          Type.atom("helpers"),
          Type.atom("add"),
          Type.list([Type.integer(2), Type.integer(3)]),
          Type.alias("CallTestModule"),
        );

        assert.deepStrictEqual(result, Type.integer(5));
      });

      it("resolves atom args to bindings", () => {
        const itemRegistry = {
          register: (item) => item.label,
        };

        const myWidget = {label: "my_widget"};

        moduleProxy.__jsBindings__.set("Registry", itemRegistry);
        moduleProxy.__jsBindings__.set("Widget", myWidget);

        const result = call(
          Type.atom("Registry"),
          Type.atom("register"),
          Type.list([Type.atom("Widget")]),
          Type.alias("CallTestModule"),
        );

        assert.deepStrictEqual(result, Type.bitstring("my_widget"));
      });

      it("preserves 'this' binding for methods that depend on it", () => {
        const container = document.createElement("div");
        container.id = "test-bind-target";
        document.body.appendChild(container);

        const result = call(
          box(document),
          Type.atom("getElementById"),
          Type.list([Type.bitstring("test-bind-target")]),
          Type.alias("CallTestModule"),
        );

        const ref = Type.mapGet(result, Type.atom("value"));

        assert.isTrue(Type.isReference(ref));
        assert.strictEqual(ERTS.nativeObjectRegistry.get(ref), container);

        const expected = Type.nativeValueStruct("object", ref);

        assert.deepStrictEqual(result, expected);

        container.remove();
      });

      it("returns a Task struct when JS method returns a Promise", () => {
        const httpClient = {fetchData: async () => 42};
        moduleProxy.__jsBindings__.set("HttpClient", httpClient);

        const result = call(
          Type.atom("HttpClient"),
          Type.atom("fetchData"),
          Type.list(),
          Type.alias("CallTestModule"),
        );

        const mfa = Type.tuple([
          Type.alias("Hologram.JS"),
          Type.atom("call"),
          Type.integer(3),
        ]);

        const ref = Type.mapGet(result, Type.atom("ref"));

        const expected = Type.taskStruct(mfa, ERTS.INIT_PID, ref);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("call_function/3", () => {
      const callFunction = Elixir_Hologram_JS["call_function/3"];
      let moduleProxy;

      beforeEach(() => {
        delete globalThis.Elixir_CallFunctionTestModule;

        Interpreter.defineManuallyPortedFunction(
          "CallFunctionTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        moduleProxy = Interpreter.moduleProxy(
          Type.alias("CallFunctionTestModule"),
        );
      });

      it("calls imported binding directly", () => {
        const myMultiply = (a, b) => a * b;
        moduleProxy.__jsBindings__.set("multiply", myMultiply);

        const result = callFunction(
          Type.atom("multiply"),
          Type.list([Type.integer(3), Type.integer(7)]),
          Type.alias("CallFunctionTestModule"),
        );

        assert.deepStrictEqual(result, Type.integer(21));
      });

      it("falls back to global function", () => {
        globalThis.__testGlobalFn__ = (x) => x + 100;

        const result = callFunction(
          Type.atom("__testGlobalFn__"),
          Type.list([Type.integer(5)]),
          Type.alias("CallFunctionTestModule"),
        );

        assert.deepStrictEqual(result, Type.integer(105));

        delete globalThis.__testGlobalFn__;
      });

      it("passes a NaN native value to the function as NaN", () => {
        moduleProxy.__jsBindings__.set("isNaN", Number.isNaN);

        const result = callFunction(
          Type.atom("isNaN"),
          Type.list([Type.nativeValueStruct("number", Type.atom("nan"))]),
          Type.alias("CallFunctionTestModule"),
        );

        assert.deepStrictEqual(result, Type.boolean(true));
      });

      it("returns a Task struct when function returns a Promise", () => {
        const myAsyncDouble = async (x) => x * 2;
        moduleProxy.__jsBindings__.set("asyncDouble", myAsyncDouble);

        const result = callFunction(
          Type.atom("asyncDouble"),
          Type.list([Type.integer(10)]),
          Type.alias("CallFunctionTestModule"),
        );

        const mfa = Type.tuple([
          Type.alias("Hologram.JS"),
          Type.atom("call"),
          Type.integer(3),
        ]);

        const ref = Type.mapGet(result, Type.atom("ref"));

        const expected = Type.taskStruct(mfa, ERTS.INIT_PID, ref);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("delete/3", () => {
      const deleteFn = Elixir_Hologram_JS["delete/3"];

      beforeEach(() => {
        delete globalThis.Elixir_DeleteTestModule;
      });

      it("deletes property from receiver", () => {
        class Settings {
          static theme = "light";
          static lang = "en";
        }

        Interpreter.defineManuallyPortedFunction(
          "DeleteTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("DeleteTestModule"),
        );

        moduleProxy.__jsBindings__.set("AppSettings", Settings);

        deleteFn(
          Type.atom("AppSettings"),
          Type.atom("theme"),
          Type.alias("DeleteTestModule"),
        );

        assert.strictEqual(Settings.theme, undefined);
        assert.isFalse("theme" in Settings);
        assert.strictEqual(Settings.lang, "en");
      });

      it("returns the receiver", () => {
        class Settings {
          static theme = "light";
        }

        Interpreter.defineManuallyPortedFunction(
          "DeleteTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("DeleteTestModule"),
        );

        moduleProxy.__jsBindings__.set("AppSettings", Settings);

        const result = deleteFn(
          Type.atom("AppSettings"),
          Type.atom("theme"),
          Type.alias("DeleteTestModule"),
        );

        assert.deepStrictEqual(result, Type.atom("AppSettings"));
      });
    });

    describe("dispatch_event/5", () => {
      const dispatchEvent = Elixir_Hologram_JS["dispatch_event/5"];

      beforeEach(() => {
        delete globalThis.Elixir_DispatchEventTestModule;

        Interpreter.defineManuallyPortedFunction(
          "DispatchEventTestModule",
          "dummy/0",
          "public",
          () => {},
        );
      });

      it("dispatches CustomEvent on target with no opts", () => {
        const target = document.createElement("div");
        let dispatched = null;

        target.addEventListener("chart:update", (event) => {
          dispatched = event;
        });

        dispatchEvent(
          box(target),
          Type.atom("CustomEvent"),
          Type.bitstring("chart:update"),
          Type.map(),
          Type.alias("DispatchEventTestModule"),
        );

        assert.instanceOf(dispatched, CustomEvent);
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(dispatched.type, "chart:update");
        assert.isNull(dispatched.detail);
      });

      it("dispatches CustomEvent with detail opts", () => {
        const target = document.createElement("div");
        let dispatched = null;

        target.addEventListener("chart:update", (event) => {
          dispatched = event;
        });

        const opts = Type.map([
          [
            Type.atom("detail"),
            Type.map([[Type.atom("data"), Type.integer(42)]]),
          ],
        ]);

        dispatchEvent(
          box(target),
          Type.atom("CustomEvent"),
          Type.bitstring("chart:update"),
          opts,
          Type.alias("DispatchEventTestModule"),
        );

        assert.deepStrictEqual(dispatched.detail, {data: 42});
      });

      it("dispatches native Event type with opts", () => {
        const target = document.createElement("div");
        let dispatched = null;

        target.addEventListener("click", (event) => {
          dispatched = event;
        });

        const opts = Type.map([[Type.atom("bubbles"), Type.atom("true")]]);

        dispatchEvent(
          box(target),
          Type.atom("MouseEvent"),
          Type.bitstring("click"),
          opts,
          Type.alias("DispatchEventTestModule"),
        );

        assert.instanceOf(dispatched, MouseEvent);
        assert.isTrue(dispatched.bubbles);
      });

      it("dispatches on a form with a field named dispatchEvent", () => {
        const form = document.createElement("form");
        form.innerHTML = '<input name="dispatchEvent">';
        hideFormProperties(form);

        let dispatched = null;

        form.addEventListener("chart:update", (event) => {
          dispatched = event;
        });

        dispatchEvent(
          box(form),
          Type.atom("CustomEvent"),
          Type.bitstring("chart:update"),
          Type.map(),
          Type.alias("DispatchEventTestModule"),
        );

        assert.strictEqual(dispatched.target, form);
      });

      it("resolves atom target to globalThis (e.g. :document)", () => {
        let dispatched = null;

        document.addEventListener("app:ready", (event) => {
          dispatched = event;
        });

        dispatchEvent(
          Type.atom("document"),
          Type.atom("CustomEvent"),
          Type.bitstring("app:ready"),
          Type.map(),
          Type.alias("DispatchEventTestModule"),
        );

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(dispatched.type, "app:ready");
      });

      it("returns boxed boolean result from dispatchEvent()", () => {
        const target = document.createElement("div");

        const result = dispatchEvent(
          box(target),
          Type.atom("CustomEvent"),
          Type.bitstring("test:event"),
          Type.map(),
          Type.alias("DispatchEventTestModule"),
        );

        assert.deepStrictEqual(result, Type.atom("true"));
      });

      it("returns boxed false when event is cancelled", () => {
        const target = document.createElement("div");

        target.addEventListener("test:cancel", (event) => {
          event.preventDefault();
        });

        const opts = Type.map([[Type.atom("cancelable"), Type.atom("true")]]);

        const result = dispatchEvent(
          box(target),
          Type.atom("CustomEvent"),
          Type.bitstring("test:cancel"),
          opts,
          Type.alias("DispatchEventTestModule"),
        );

        assert.deepStrictEqual(result, Type.atom("false"));
      });
    });

    describe("element/1", () => {
      const element = Elixir_Hologram_JS["element/1"];

      // The native object a native value struct holds.
      const nativeObject = (nativeValue) =>
        ERTS.nativeObjectRegistry.get(
          Type.mapGet(nativeValue, Type.atom("value")),
        );

      const putElement = (ref, domElement) =>
        ElementRefRegistry.replace(
          new Map([[Type.encodeMapKey(ref), domElement]]),
          Type.alias("MyPage"),
        );

      afterEach(() => {
        ElementRefRegistry.clear();
        ElementRefRegistry.pageRefNames = new Map();
      });

      it("returns the element rendered under an atom ref", () => {
        const domElement = document.createElement("input");
        putElement(Type.atom("search"), domElement);

        const result = element(Type.atom("search"));

        assert.isTrue(Type.isNativeValueStruct(result));
        assert.strictEqual(nativeObject(result), domElement);
      });

      it("returns the element rendered under a tuple ref", () => {
        const domElement = document.createElement("li");
        const ref = Type.tuple([Type.atom("message"), Type.integer(42)]);
        putElement(ref, domElement);

        assert.strictEqual(nativeObject(element(ref)), domElement);
      });

      it("returns a native value unchanged", () => {
        const nativeValue = box(document.createElement("div"));

        assert.strictEqual(element(nativeValue), nativeValue);
      });

      it("returns the window for :window", () => {
        assert.strictEqual(nativeObject(element(Type.atom("window"))), window);
      });

      it("returns the document for :document", () => {
        assert.strictEqual(
          nativeObject(element(Type.atom("document"))),
          document,
        );
      });

      it("raises for a value that is neither a ref nor a native value", () => {
        assertBoxedError(
          () => element(Type.bitstring("search")),
          "Hologram.MisuseError",
          'JS.element/1 takes a ref, like :search or {:message, 42}, or a native value, got: "search"',
        );
      });

      it("raises for a value that isn't a ref, with the reason", () => {
        assertBoxedError(
          () => element(Type.tuple([Type.atom("message"), Type.nil()])),
          "Hologram.MisuseError",
          "JS.element/1 takes a ref, like :search or {:message, 42}, or a native value, got: {:message, nil} - nil, true and false can't be in an identifier",
        );
      });

      it("raises for an Elixir reference, with a hint", () => {
        const ref = Type.reference(
          NodeTable.CLIENT_NODE,
          NodeTable.clientCreation,
          [3, 2, 1],
        );

        assertBoxedError(
          () => element(ref),
          "Hologram.MisuseError",
          "JS.element/1 takes a ref, like :search or {:message, 42}, or a native value, got: #Reference<0.1.2.3> - an element ref is an identifier, not an Elixir reference",
        );
      });

      it("raises with a hint when the page declares a ref close to it", () => {
        ElementRefRegistry.putPageRefNames("Elixir.MyPage", [["search", 0]]);
        putElement(Type.atom("menu"), document.createElement("nav"));

        assertBoxedError(
          () => element(Type.atom("serch")),
          "Hologram.MisuseError",
          "no element is rendered under the ref :serch - did you mean :search?",
        );
      });

      it("raises when nothing is rendered under the ref", () => {
        putElement(Type.atom("search"), document.createElement("input"));

        assertBoxedError(
          () => element(Type.tuple([Type.atom("message"), Type.integer(42)])),
          "Hologram.MisuseError",
          "no element is rendered under the ref {:message, 42}",
        );
      });
    });

    describe("eval/1", () => {
      const evalFn = Elixir_Hologram_JS["eval/1"];

      it("evaluates expression and boxes the result", () => {
        const expression = Type.bitstring("1 + 2");

        assert.deepStrictEqual(evalFn(expression), Type.integer(3));
      });

      it("boxes NaN as a Hologram.JS.NativeValue struct", () => {
        const expected = Type.nativeValueStruct("number", Type.atom("nan"));

        assert.deepStrictEqual(evalFn(Type.bitstring("NaN")), expected);
      });
    });

    describe("exec/1", () => {
      const exec = Elixir_Hologram_JS["exec/1"];

      it("delegates to Interpreter.evaluateJavaScriptCode() and boxes the result", () => {
        const code = Type.bitstring("return 1 + 2");

        assert.deepStrictEqual(exec(code), Type.integer(3));
      });
    });

    describe("get/3", () => {
      const get = Elixir_Hologram_JS["get/3"];

      beforeEach(() => {
        delete globalThis.Elixir_GetTestModule;
      });

      it("gets property from receiver and boxes result", () => {
        class Config {
          static version = 3;
        }

        Interpreter.defineManuallyPortedFunction(
          "GetTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("GetTestModule"),
        );

        moduleProxy.__jsBindings__.set("AppConfig", Config);

        const result = get(
          Type.atom("AppConfig"),
          Type.atom("version"),
          Type.alias("GetTestModule"),
        );

        assert.deepStrictEqual(result, Type.integer(3));
      });

      it("returns NativeValue struct for undefined properties", () => {
        class Config {}

        Interpreter.defineManuallyPortedFunction(
          "GetTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("GetTestModule"),
        );

        moduleProxy.__jsBindings__.set("AppConfig", Config);

        const result = get(
          Type.atom("AppConfig"),
          Type.atom("missing"),
          Type.alias("GetTestModule"),
        );

        const expected = Type.nativeValueStruct("undefined", Type.nil());

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("instanceof/3", () => {
      const instanceofFn = Elixir_Hologram_JS["instanceof/3"];

      beforeEach(() => {
        delete globalThis.Elixir_InstanceofTestModule;
      });

      it("returns true when value is an instance of the class", () => {
        class Calculator {}
        const instance = new Calculator();

        Interpreter.defineManuallyPortedFunction(
          "InstanceofTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("InstanceofTestModule"),
        );

        moduleProxy.__jsBindings__.set("Calc", Calculator);

        const result = instanceofFn(
          box(instance),
          Type.atom("Calc"),
          Type.alias("InstanceofTestModule"),
        );

        assert.deepStrictEqual(result, Type.atom("true"));
      });

      it("returns false when value is not an instance of the class", () => {
        class Calculator {}
        class Widget {}
        const instance = new Widget();

        Interpreter.defineManuallyPortedFunction(
          "InstanceofTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("InstanceofTestModule"),
        );

        moduleProxy.__jsBindings__.set("Calc", Calculator);

        const result = instanceofFn(
          box(instance),
          Type.atom("Calc"),
          Type.alias("InstanceofTestModule"),
        );

        assert.deepStrictEqual(result, Type.atom("false"));
      });
    });

    describe("new/3", () => {
      const new3 = Elixir_Hologram_JS["new/3"];

      beforeEach(() => {
        delete globalThis.Elixir_NewTestModule;
      });

      it("instantiates class with unboxed args and boxes result", () => {
        class Calculator {
          constructor(value) {
            this.initial = value;
          }
        }

        Interpreter.defineManuallyPortedFunction(
          "NewTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("NewTestModule"),
        );

        moduleProxy.__jsBindings__.set("Calc", Calculator);

        const result = new3(
          Type.atom("Calc"),
          Type.list([Type.integer(10)]),
          Type.alias("NewTestModule"),
        );

        const ref = Type.mapGet(result, Type.atom("value"));

        assert.isTrue(Type.isReference(ref));

        const jsInstance = ERTS.nativeObjectRegistry.get(ref);
        assert.instanceOf(jsInstance, Calculator);
        assert.strictEqual(jsInstance.initial, 10);

        const expected = Type.nativeValueStruct("object", ref);

        assert.deepStrictEqual(result, expected);
      });

      it("resolves atom args to bindings", () => {
        class DefaultOpts {
          constructor() {
            this.enabled = true;
          }
        }

        class Widget {
          constructor(opts) {
            this.opts = opts;
          }
        }

        Interpreter.defineManuallyPortedFunction(
          "NewTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("NewTestModule"),
        );

        moduleProxy.__jsBindings__.set("MyWidget", Widget);
        moduleProxy.__jsBindings__.set("Options", DefaultOpts);

        const result = new3(
          Type.atom("MyWidget"),
          Type.list([Type.atom("Options")]),
          Type.alias("NewTestModule"),
        );

        const ref = Type.mapGet(result, Type.atom("value"));

        assert.isTrue(Type.isReference(ref));

        const jsInstance = ERTS.nativeObjectRegistry.get(ref);
        assert.instanceOf(jsInstance, Widget);
        assert.strictEqual(jsInstance.opts, DefaultOpts);

        const expected = Type.nativeValueStruct("object", ref);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("set/4", () => {
      const set = Elixir_Hologram_JS["set/4"];

      beforeEach(() => {
        delete globalThis.Elixir_SetTestModule;
      });

      it("sets property on receiver with unboxed value", () => {
        class Settings {
          static theme = "light";
        }

        Interpreter.defineManuallyPortedFunction(
          "SetTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("SetTestModule"),
        );
        moduleProxy.__jsBindings__.set("AppSettings", Settings);

        set(
          Type.atom("AppSettings"),
          Type.atom("theme"),
          Type.bitstring("dark"),
          Type.alias("SetTestModule"),
        );

        assert.strictEqual(Settings.theme, "dark");
      });

      it("returns the receiver", () => {
        class Settings {
          static theme = "light";
        }

        Interpreter.defineManuallyPortedFunction(
          "SetTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("SetTestModule"),
        );
        moduleProxy.__jsBindings__.set("AppSettings", Settings);

        const result = set(
          Type.atom("AppSettings"),
          Type.atom("theme"),
          Type.bitstring("dark"),
          Type.alias("SetTestModule"),
        );

        assert.deepStrictEqual(result, Type.atom("AppSettings"));
      });

      it("resolves atom value to binding", () => {
        class Theme {
          static name = "dark";
        }

        class Config {
          static activeTheme = null;
        }

        Interpreter.defineManuallyPortedFunction(
          "SetTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        const moduleProxy = Interpreter.moduleProxy(
          Type.alias("SetTestModule"),
        );

        moduleProxy.__jsBindings__.set("AppConfig", Config);
        moduleProxy.__jsBindings__.set("DarkTheme", Theme);

        set(
          Type.atom("AppConfig"),
          Type.atom("activeTheme"),
          Type.atom("DarkTheme"),
          Type.alias("SetTestModule"),
        );

        assert.strictEqual(Config.activeTheme, Theme);
      });
    });

    describe("typeof/2", () => {
      const typeofFn = Elixir_Hologram_JS["typeof/2"];

      beforeEach(() => {
        delete globalThis.Elixir_TypeofTestModule;

        Interpreter.defineManuallyPortedFunction(
          "TypeofTestModule",
          "dummy/0",
          "public",
          () => {},
        );
      });

      describe("Elixir primitives", () => {
        it("bitstring -> string", () => {
          const result = typeofFn(
            Type.bitstring("hello"),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("string"));
        });

        it("float -> number", () => {
          const result = typeofFn(
            Type.float(3.14),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("number"));
        });

        it("integer -> number", () => {
          const result = typeofFn(
            Type.integer(42),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("number"));
        });
      });

      describe("atoms", () => {
        it("boolean true -> boolean", () => {
          const result = typeofFn(
            Type.atom("true"),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("boolean"));
        });

        it("boolean false -> boolean", () => {
          const result = typeofFn(
            Type.atom("false"),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("boolean"));
        });

        it("nil -> object", () => {
          const result = typeofFn(
            Type.atom("nil"),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("object"));
        });

        it("binding to a class -> function", () => {
          class Calculator {}

          const moduleProxy = Interpreter.moduleProxy(
            Type.alias("TypeofTestModule"),
          );

          moduleProxy.__jsBindings__.set("Calculator", Calculator);

          const result = typeofFn(
            Type.atom("Calculator"),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("function"));
        });

        it("atom not in bindings -> string", () => {
          const result = typeofFn(
            Type.atom("nonExistentBinding"),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("string"));
        });
      });

      describe("native values (via NativeValue struct)", () => {
        it("bigint -> bigint", () => {
          const result = typeofFn(box(42n), Type.alias("TypeofTestModule"));

          assert.deepStrictEqual(result, Type.bitstring("bigint"));
        });

        it("undefined -> undefined", () => {
          const result = typeofFn(
            box(undefined),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("undefined"));
        });

        it("object -> object", () => {
          class MyClass {}
          const instance = new MyClass();

          const result = typeofFn(
            box(instance),
            Type.alias("TypeofTestModule"),
          );

          assert.deepStrictEqual(result, Type.bitstring("object"));
        });

        it("function -> function", () => {
          const fn = () => 42;

          const result = typeofFn(box(fn), Type.alias("TypeofTestModule"));

          assert.deepStrictEqual(result, Type.bitstring("function"));
        });
      });
    });

    // Each port runs JS that calls back into Elixir code that raises, and catches the error, the way
    // a browser takes an error that escapes a listener.
    describe("error reports under a catcher that puts them off", () => {
      const callerModule = Type.alias("ErrorReportTestModule");

      // fn -> raise ArgumentError, "my message" end
      const raisingFun = clauseFunFixture(
        0,
        [
          {
            params: (_context) => [],
            guards: [],
            body: (_context) => Interpreter.raiseArgumentError("my message"),
          },
        ],
        Interpreter.buildContext({module: "ErrorReportTestModule"}),
      );

      let caughtErrors, moduleProxy;

      const runCallback = (callback) => {
        try {
          callback();
        } catch (error) {
          caughtErrors.push(error);
        }

        return 42;
      };

      const runRaisingFun = () => runCallback(unbox(raisingFun, callerModule));

      const assertReportBuilt = (error) => {
        assert.instanceOf(error, HologramBoxedError);
        assert.isTrue(Object.hasOwn(error, "message"));
        assert.include(error.message, "(ArgumentError) my message");
      };

      beforeEach(() => {
        delete globalThis.Elixir_ErrorReportTestModule;

        Interpreter.defineManuallyPortedFunction(
          "ErrorReportTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        moduleProxy = Interpreter.moduleProxy(callerModule);
        caughtErrors = [];

        globalThis.__runRaisingFun__ = runRaisingFun;
        HologramBoxedError.deferring = true;
      });

      afterEach(() => {
        HologramBoxedError.deferring = false;
        delete globalThis.__runRaisingFun__;
        delete globalThis.__raisingGetter__;
      });

      const cases = {
        "call/4": () => {
          moduleProxy.__jsBindings__.set("receiver", {run: runCallback});

          return [
            Type.atom("receiver"),
            Type.atom("run"),
            Type.list([raisingFun]),
            callerModule,
          ];
        },

        "call_function/3": () => {
          moduleProxy.__jsBindings__.set("run", runCallback);

          return [Type.atom("run"), Type.list([raisingFun]), callerModule];
        },

        "delete/3": () => {
          const receiver = new Proxy(
            {},
            {
              deleteProperty: () => {
                runRaisingFun();
                return true;
              },
            },
          );

          moduleProxy.__jsBindings__.set("receiver", receiver);

          return [Type.atom("receiver"), Type.atom("prop"), callerModule];
        },

        "dispatch_event/5": () => {
          const target = document.createElement("div");
          target.addEventListener("my_event", runRaisingFun);

          return [
            box(target),
            Type.atom("CustomEvent"),
            Type.bitstring("my_event"),
            Type.map(),
            callerModule,
          ];
        },

        "eval/1": () => [Type.bitstring("globalThis.__runRaisingFun__()")],

        "exec/1": () => [Type.bitstring("globalThis.__runRaisingFun__();")],

        "get/3": () => {
          moduleProxy.__jsBindings__.set("receiver", {
            get prop() {
              return runRaisingFun();
            },
          });

          return [Type.atom("receiver"), Type.atom("prop"), callerModule];
        },

        "instanceof/3": () => {
          class MyClass {
            static [Symbol.hasInstance]() {
              return runRaisingFun() === 42;
            }
          }

          moduleProxy.__jsBindings__.set("MyClass", MyClass);

          return [Type.integer(1), Type.atom("MyClass"), callerModule];
        },

        "new/3": () => {
          class MyClass {
            constructor(callback) {
              runCallback(callback);
            }
          }

          moduleProxy.__jsBindings__.set("MyClass", MyClass);

          return [Type.atom("MyClass"), Type.list([raisingFun]), callerModule];
        },

        "set/4": () => {
          moduleProxy.__jsBindings__.set("receiver", {
            set prop(callback) {
              runCallback(callback);
            },
          });

          return [
            Type.atom("receiver"),
            Type.atom("prop"),
            raisingFun,
            callerModule,
          ];
        },

        "typeof/2": () => {
          Object.defineProperty(globalThis, "__raisingGetter__", {
            get: runRaisingFun,
            configurable: true,
          });

          return [Type.atom("__raisingGetter__"), callerModule];
        },
      };

      for (const [port, buildArgs] of Object.entries(cases)) {
        it(`${port} builds the report of an error raised in the JS it runs`, () => {
          Elixir_Hologram_JS[port](...buildArgs());

          assert.isNotEmpty(caughtErrors);
          caughtErrors.forEach(assertReportBuilt);
          assert.isTrue(HologramBoxedError.deferring);
        });
      }

      it("an error that leaves the port has its report built", () => {
        moduleProxy.__jsBindings__.set("receiver", {
          run: (callback) => callback(),
        });

        runCallback(() =>
          Elixir_Hologram_JS["call/4"](
            Type.atom("receiver"),
            Type.atom("run"),
            Type.list([raisingFun]),
            callerModule,
          ),
        );

        assert.lengthOf(caughtErrors, 1);
        assertReportBuilt(caughtErrors[0]);
        assert.isTrue(HologramBoxedError.deferring);
      });
    });

    describe("errors", () => {
      const callerModule = Type.alias("ErrorsTestModule");
      const receiver = Type.atom("receiver");
      const prop = Type.atom("prop");
      const original = new TypeError("offline");

      let moduleProxy;

      const throwOriginal = () => {
        throw original;
      };

      const catchThrown = (fn) => {
        try {
          fn();
        } catch (error) {
          return error;
        }

        return assert.fail("nothing was thrown");
      };

      const callPort = (port, ...args) => Elixir_Hologram_JS[port](...args);

      const catchFromPort = (port, ...args) =>
        catchThrown(() => callPort(port, ...args));

      const field = (error, name) =>
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Type.mapGet(error.value, Type.atom(name));

      const assertJsError = (error, name, message) => {
        assert.isTrue(HologramBoxedError.isError(error));
        assert.deepStrictEqual(
          field(error, "__struct__"),
          Type.alias("Hologram.JSError"),
        );
        assert.deepStrictEqual(
          field(error, "name"),
          name === null ? Type.nil() : Type.bitstring(name),
        );

        if (message !== undefined) {
          assert.deepStrictEqual(
            field(error, "message"),
            Type.bitstring(message),
          );
        }
      };

      const assertOriginal = (error) => {
        assertJsError(error, "TypeError", "offline");
        assert.strictEqual(error.originalError, original);
      };

      const bind = (name, value) => moduleProxy.__jsBindings__.set(name, value);

      const nativeValue = (value) =>
        Type.nativeValueStruct(typeof value, ERTS.registerNativeObject(value));

      beforeEach(() => {
        delete globalThis.Elixir_ErrorsTestModule;

        Interpreter.defineManuallyPortedFunction(
          "ErrorsTestModule",
          "dummy/0",
          "public",
          () => {},
        );

        moduleProxy = Interpreter.moduleProxy(callerModule);

        globalThis.__throwOriginal__ = throwOriginal;

        Object.defineProperty(globalThis, "__throwingGetter__", {
          get: throwOriginal,
          configurable: true,
        });
      });

      afterEach(() => {
        delete globalThis.__throwOriginal__;
        delete globalThis.__throwingGetter__;
      });

      describe("an operation that throws", () => {
        class ThrowingClass {
          constructor() {
            throwOriginal();
          }

          static [Symbol.hasInstance]() {
            throwOriginal();
          }
        }

        const throwingReceiver = new Proxy(
          {},
          {
            deleteProperty: throwOriginal,
            get: throwOriginal,
            set: throwOriginal,
          },
        );

        const empty = Type.list();

        const cases = {
          "call/4, a method": () => [
            bind("receiver", {prop: throwOriginal}),
            [receiver, prop, empty, callerModule],
          ],
          "call/4, reading the method": () => [
            bind("receiver", throwingReceiver),
            [receiver, prop, empty, callerModule],
          ],
          "call_function/3": () => [
            bind("prop", throwOriginal),
            [prop, empty, callerModule],
          ],
          "delete/3": () => [
            bind("receiver", throwingReceiver),
            [receiver, prop, callerModule],
          ],
          "dispatch_event/5, the constructor": () => [
            bind("receiver", document.createElement("div")),
            [
              receiver,
              nativeValue(ThrowingClass),
              Type.bitstring("my_event"),
              Type.map(),
              callerModule,
            ],
          ],
          "dispatch_event/5, the dispatch": () => [
            bind("receiver", {dispatchEvent: throwOriginal}),
            [
              receiver,
              Type.atom("CustomEvent"),
              Type.bitstring("my_event"),
              Type.map(),
              callerModule,
            ],
          ],
          "eval/1": () => [null, [Type.bitstring("__throwOriginal__()")]],
          "exec/1": () => [null, [Type.bitstring("__throwOriginal__();")]],
          "get/3": () => [
            bind("receiver", throwingReceiver),
            [receiver, prop, callerModule],
          ],
          "instanceof/3": () => [
            null,
            [Type.integer(1), nativeValue(ThrowingClass), callerModule],
          ],
          "new/3": () => [
            null,
            [nativeValue(ThrowingClass), empty, callerModule],
          ],
          "set/4": () => [
            bind("receiver", throwingReceiver),
            [receiver, prop, Type.integer(1), callerModule],
          ],
        };

        for (const [name, build] of Object.entries(cases)) {
          it(name, () => {
            const [, args] = build();

            assertOriginal(catchFromPort(name.split(",")[0], ...args));
          });
        }
      });

      describe("a call of something that isn't a function", () => {
        const catchFromCall = (target, fun) =>
          catchFromPort("call/4", target, fun, Type.list(), callerModule);

        const catchFromCallFunction = (fun) =>
          catchFromPort("call_function/3", fun, Type.list(), callerModule);

        it("a method of a receiver given as an atom", () => {
          bind("receiver", {});

          assertJsError(
            catchFromCall(receiver, prop),
            "TypeError",
            "receiver.prop is not a function",
          );
        });

        it("a method of any other receiver", () => {
          assertJsError(
            catchFromCall(nativeValue({prop: 1}), prop),
            "TypeError",
            "prop is not a function",
          );
        });

        it("a name without a receiver", () => {
          bind("prop", {});

          assertJsError(
            catchFromCallFunction(prop),
            "TypeError",
            "prop is not a function",
          );
        });

        it("a native value without a receiver", () => {
          assertJsError(
            catchFromCallFunction(box(undefined)),
            "TypeError",
            "a value of type undefined is not a function",
          );
        });

        it("nil without a receiver", () => {
          assertJsError(
            catchFromCallFunction(Type.nil()),
            "TypeError",
            "nil is not a function",
          );
        });
      });

      describe("a target that can't receive events", () => {
        const catchFromDispatch = (target) =>
          catchFromPort(
            "dispatch_event/5",
            target,
            Type.atom("CustomEvent"),
            Type.bitstring("my_event"),
            Type.map(),
            callerModule,
          );

        it("given as an atom", () => {
          bind("receiver", {});

          assertJsError(
            catchFromDispatch(receiver),
            "TypeError",
            "receiver.dispatchEvent is not a function",
          );
        });

        it("any other target", () => {
          for (const target of [nativeValue({}), Type.bitstring("abc")]) {
            assertJsError(
              catchFromDispatch(target),
              "TypeError",
              "dispatchEvent is not a function",
            );
          }
        });
      });

      describe("a null or undefined receiver", () => {
        const eventArgs = [
          Type.bitstring("my_event"),
          Type.map(),
          callerModule,
        ];

        const cases = {
          "call/4": {
            args: [prop, Type.list(), callerModule],
            message: (text) =>
              `Cannot read properties of ${text} (reading 'prop')`,
          },
          "delete/3": {
            args: [prop, callerModule],
            message: (text) =>
              `Cannot delete properties of ${text} (deleting 'prop')`,
          },
          "dispatch_event/5": {
            args: [Type.atom("CustomEvent"), ...eventArgs],
            message: (text) =>
              `Cannot dispatch events on ${text} (dispatching 'my_event')`,
          },
          "get/3": {
            args: [prop, callerModule],
            message: (text) =>
              `Cannot read properties of ${text} (reading 'prop')`,
          },
          "set/4": {
            args: [prop, Type.integer(1), callerModule],
            message: (text) =>
              `Cannot set properties of ${text} (setting 'prop')`,
          },
        };

        const receivers = {
          nil: () => [Type.nil(), "null"],
          "an undefined native value": () => [box(undefined), "undefined"],
          "a binding that is undefined": () => {
            bind("receiver", undefined);
            return [receiver, "undefined"];
          },
        };

        for (const [port, {args, message}] of Object.entries(cases)) {
          for (const [name, build] of Object.entries(receivers)) {
            it(`${port}, ${name}`, () => {
              const [target, text] = build();

              assertJsError(
                catchFromPort(port, target, ...args),
                "TypeError",
                message(text),
              );
            });
          }
        }

        it("a method of nil that is the name of a global", () => {
          globalThis.__globalFunction__ = sinon.spy();

          try {
            assertJsError(
              catchFromPort(
                "call/4",
                Type.nil(),
                Type.atom("__globalFunction__"),
                Type.list(),
                callerModule,
              ),
              "TypeError",
              "Cannot read properties of null (reading '__globalFunction__')",
            );

            sinon.assert.notCalled(globalThis.__globalFunction__);
          } finally {
            delete globalThis.__globalFunction__;
          }
        });

        it("instanceof/3 gives false for a null or undefined value", () => {
          for (const value of [Type.nil(), box(undefined)]) {
            assert.deepStrictEqual(
              callPort("instanceof/3", value, Type.atom("Map"), callerModule),
              Type.boolean(false),
            );
          }
        });
      });

      describe("a class that can't be used", () => {
        const constructorPorts = {
          "dispatch_event/5": (term) => [
            nativeValue(new EventTarget()),
            term,
            Type.bitstring("my_event"),
            Type.map(),
            callerModule,
          ],
          "new/3": (term) => [term, Type.list(), callerModule],
        };

        const ports = {
          ...constructorPorts,
          "instanceof/3": (term) => [Type.integer(1), term, callerModule],
        };

        const values = {
          nil: () => [Type.nil(), "nil"],
          "an undefined native value": () => [
            box(undefined),
            "a value of type undefined",
          ],
          "an object by its name": () => {
            bind("receiver", {});
            return [receiver, "receiver"];
          },
          "an object as a native value": () => [
            nativeValue({}),
            "a value of type object",
          ],
        };

        for (const [port, buildArgs] of Object.entries(ports)) {
          const expectation =
            port === "instanceof/3" ? "is not a class" : "is not a constructor";

          for (const [name, build] of Object.entries(values)) {
            it(`${port}, ${name}`, () => {
              const [term, text] = build();

              assertJsError(
                catchFromPort(port, ...buildArgs(term)),
                "TypeError",
                `${text} ${expectation}`,
              );
            });
          }
        }

        for (const [port, buildArgs] of Object.entries(constructorPorts)) {
          it(`${port}, an arrow function`, () => {
            bind("prop", () => ({}));

            assertJsError(
              catchFromPort(port, ...buildArgs(prop)),
              "TypeError",
              "prop is not a constructor",
            );
          });

          it(`${port}, a revoked proxy of a class`, () => {
            const {proxy, revoke} = Proxy.revocable(class {}, {});
            revoke();
            bind("prop", proxy);

            assertJsError(catchFromPort(port, ...buildArgs(prop)), "TypeError");
          });
        }

        it("new/3, a stack that is full in the check", () => {
          bind("prop", class {});

          const stub = sinon
            .stub(globalThis, "Proxy")
            .throws(new RangeError("Maximum call stack size exceeded"));

          let error;

          // The assertions use Proxy too, so they come after the stub is gone
          try {
            error = catchFromPort("new/3", prop, Type.list(), callerModule);
          } finally {
            stub.restore();
          }

          assertJsError(
            error,
            "RangeError",
            "Maximum call stack size exceeded",
          );
        });

        it("the args aren't unboxed for a class that isn't a constructor", () => {
          assertJsError(
            catchFromPort(
              "new/3",
              Type.nil(),
              Type.list([Type.atom("__throwingGetter__")]),
              callerModule,
            ),
            "TypeError",
            "nil is not a constructor",
          );
        });

        it("instanceof/3 takes an object with a Symbol.hasInstance method", () => {
          bind("receiver", {[Symbol.hasInstance]: (value) => value === 1});

          assert.deepStrictEqual(
            callPort("instanceof/3", Type.integer(1), receiver, callerModule),
            Type.boolean(true),
          );
        });

        it("instanceof/3 takes a generator function", () => {
          function* generate() {}
          bind("prop", generate);

          assert.deepStrictEqual(
            callPort(
              "instanceof/3",
              nativeValue(generate()),
              prop,
              callerModule,
            ),
            Type.boolean(true),
          );
        });

        it("instanceof/3, a Symbol.hasInstance getter that throws", () => {
          bind("receiver", {
            get [Symbol.hasInstance]() {
              return throwOriginal();
            },
          });

          assertOriginal(
            catchFromPort(
              "instanceof/3",
              Type.integer(1),
              receiver,
              callerModule,
            ),
          );
        });

        // The operation runs the traps once, so a check that ran them too would add to the list
        it("the check runs no trap of a proxied class", () => {
          const traps = [];

          // Records the name of each trap, and does what the proxy does without it
          const handler = new Proxy(
            {},
            {
              get: (_target, trap) => {
                traps.push(trap);
                return undefined;
              },
            },
          );

          const ProxiedEvent = new Proxy(CustomEvent, handler);
          bind("prop", ProxiedEvent);

          const operations = {
            "dispatch_event/5": () => new ProxiedEvent("my_event", {}),
            "instanceof/3": () => 1 instanceof ProxiedEvent,
            "new/3": () => new ProxiedEvent("my_event"),
          };

          const args = {
            ...ports,
            "new/3": (term) => [
              term,
              Type.list([Type.bitstring("my_event")]),
              callerModule,
            ],
          };

          for (const [port, operation] of Object.entries(operations)) {
            traps.length = 0;
            operation();
            const expected = [...traps];

            traps.length = 0;
            callPort(port, ...args[port](prop));

            assert.isNotEmpty(expected);
            assert.deepStrictEqual(traps, expected);
          }
        });
      });

      describe("a name that is neither a binding nor a global", () => {
        const missing = Type.atom("__missing__");
        const empty = Type.list();

        const message =
          'there is no JS binding or global named "__missing__" in scope in ErrorsTestModule (is a js_import declaration missing, or does this browser not have it?)';

        const cases = {
          "call/4, the receiver": [missing, prop, empty, callerModule],
          "call_function/3": [missing, empty, callerModule],
          "delete/3": [missing, prop, callerModule],
          "dispatch_event/5, the target": [
            missing,
            Type.atom("CustomEvent"),
            Type.bitstring("my_event"),
            Type.map(),
            callerModule,
          ],
          "dispatch_event/5, the event type": [
            nativeValue(new EventTarget()),
            missing,
            Type.bitstring("my_event"),
            Type.map(),
            callerModule,
          ],
          "get/3": [missing, prop, callerModule],
          "instanceof/3, the value": [missing, Type.atom("Map"), callerModule],
          "instanceof/3, the class": [Type.integer(1), missing, callerModule],
          "new/3": [missing, empty, callerModule],
          "set/4": [missing, prop, Type.integer(1), callerModule],
        };

        for (const [name, args] of Object.entries(cases)) {
          it(name, () => {
            assertBoxedError(
              () => callPort(name.split(",")[0], ...args),
              "Hologram.MisuseError",
              message,
            );
          });
        }

        // Does what a compiled function with a try does
        const runWithHandler = (handler) => {
          try {
            return callPort("get/3", missing, prop, callerModule);
          } catch (error) {
            if (!(error instanceof HologramBoxedError)) throw error;

            return handler(Interpreter.catchError(error));
          }
        };

        it("can be rescued", () => {
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          const struct = runWithHandler((error) => error.value);

          assert.deepStrictEqual(
            struct,
            Type.errorStruct("Hologram.MisuseError", message),
          );
        });

        it("runs an after block, and goes on with its report", () => {
          const afterBlock = sinon.spy();

          assertBoxedError(
            () =>
              runWithHandler((error) => {
                afterBlock();
                // eslint-disable-next-line hologram/no-term-field-access -- not a term
                return Interpreter.rawRaise(error.kind, error.value, error);
              }),
            "Hologram.MisuseError",
            message,
          );

          sinon.assert.calledOnce(afterBlock);
        });
      });

      it("a property of a frozen object", () => {
        bind("receiver", Object.freeze({prop: 1}));

        assertJsError(
          catchFromPort("set/4", receiver, prop, Type.integer(2), callerModule),
          "TypeError",
        );

        assertJsError(
          catchFromPort("delete/3", receiver, prop, callerModule),
          "TypeError",
        );
      });

      it("a syntax error in the code", () => {
        for (const port of ["eval/1", "exec/1"]) {
          assertJsError(
            catchFromPort(port, Type.bitstring("return ((")),
            "SyntaxError",
          );
        }
      });

      // A document that runs no scripts stands in for a Content Security Policy that refuses them
      it("code the Content Security Policy refuses", () => {
        const originalDocument = globalThis.document;
        const originalWindow = globalThis.window;
        const refusingWindow = new JSDOM("", {url: "http://localhost"}).window;

        globalThis.document = refusingWindow.document;
        globalThis.window = refusingWindow;
        ScriptEvaluator.compile = compileInScriptElement;

        try {
          for (const port of ["eval/1", "exec/1"]) {
            assertJsError(
              catchFromPort(port, Type.bitstring("1")),
              "EvalError",
              "JavaScript code could not be run: the document's Content Security Policy refused the script element running it",
            );
          }
        } finally {
          ScriptEvaluator.compile = compileInTestRealm;
          globalThis.document = originalDocument;
          globalThis.window = originalWindow;
        }
      });

      describe("a result that can't be boxed", () => {
        it("a getter that throws", () => {
          bind("receiver", {
            prop: {
              get a() {
                return throwOriginal();
              },
            },
          });

          assertOriginal(catchFromPort("get/3", receiver, prop, callerModule));
        });

        it("a value that contains itself", () => {
          const cyclic = [];
          cyclic.push(cyclic);
          bind("receiver", {prop: () => cyclic});

          assertJsError(
            catchFromPort("call/4", receiver, prop, Type.list(), callerModule),
            "TypeError",
            "cyclic value",
          );
        });
      });

      describe("a global whose getter throws", () => {
        const global = Type.atom("__throwingGetter__");

        it("as the receiver", () => {
          assertOriginal(catchFromPort("get/3", global, prop, callerModule));
        });

        it("in the args", () => {
          bind("receiver", {prop: () => 1});

          assertOriginal(
            catchFromPort(
              "call/4",
              receiver,
              prop,
              Type.list([global]),
              callerModule,
            ),
          );
        });
      });

      describe("a map key that can't be turned into text", () => {
        class ThrowingKey {
          toString() {
            return throwOriginal();
          }
        }

        const throwingKey = () => nativeValue(new ThrowingKey());

        const keys = {
          "an object": throwingKey,
          "an object nested in a tuple": () => Type.tuple([throwingKey()]),
          "an array whose length throws": () =>
            nativeValue(
              new Proxy([], {
                get: (target, key) =>
                  key === "length" ? throwOriginal() : Reflect.get(target, key),
              }),
            ),
        };

        for (const [name, buildKey] of Object.entries(keys)) {
          it(name, () => {
            const term = Type.map([[buildKey(), Type.integer(1)]]);

            assertOriginal(catchFromPort("typeof/2", term, callerModule));
          });
        }
      });

      it("a map key that becomes a symbol stays a symbol", () => {
        const symbol = Symbol("my_symbol");
        const key = nativeValue({[Symbol.toPrimitive]: () => symbol});

        const result = unbox(Type.map([[key, Type.integer(1)]]), callerModule);

        assert.equal(result[symbol], 1);
      });

      it("an error of the runtime in unboxing stays as it is", () => {
        const error = new TypeError("my fault");
        const stub = sinon.stub(Bitstring, "toText").throws(error);
        bind("receiver", {prop: () => 1});

        try {
          assert.strictEqual(
            catchFromPort(
              "call/4",
              receiver,
              prop,
              Type.list([Type.bitstring("a")]),
              callerModule,
            ),
            error,
          );
        } finally {
          stub.restore();
        }
      });

      it("the report is built when nothing puts it off", () => {
        bind("receiver", {prop: throwOriginal});
        const args = [receiver, prop, Type.list(), callerModule];

        const error = catchFromPort("call/4", ...args);

        assert.isTrue(Object.hasOwn(error, "message"));
        assert.strictEqual(error.cause, original);

        HologramBoxedError.deferring = true;

        try {
          assert.isFalse(
            Object.hasOwn(catchFromPort("call/4", ...args), "message"),
          );
        } finally {
          HologramBoxedError.deferring = false;
        }
      });

      describe("through a callback", () => {
        let seen;

        const callbackFun = (body) =>
          clauseFunFixture(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("x")],
                guards: [],
                body: body,
              },
            ],
            Interpreter.buildContext({module: "ErrorsTestModule"}),
          );

        // Calls JS that calls the callback with the given arg, keeps what that throws, and throws it on
        const catchThroughCallback = (body, arg = 1) => {
          bind("receiver", {
            prop: (callback) => {
              seen = catchThrown(() => callback(arg));
              throw seen;
            },
          });

          return catchFromPort(
            "call/4",
            receiver,
            prop,
            Type.list([callbackFun(body)]),
            callerModule,
          );
        };

        const throwInJs = (value) => {
          let innerError;

          const outerError = catchThroughCallback(() => {
            bind("inner", () => {
              throw value;
            });

            innerError = catchFromPort(
              "call_function/3",
              Type.atom("inner"),
              Type.list(),
              callerModule,
            );

            throw innerError;
          });

          return {innerError, outerError};
        };

        it("an error of the runtime stays uncatchable", () => {
          const error = new TypeError("my fault");

          const result = catchThroughCallback(() => {
            throw error;
          });

          assert.strictEqual(seen, error);
          assert.strictEqual(result, error);
        });

        it("an error of the runtime in unboxing the result stays uncatchable", () => {
          const error = new TypeError("my fault");
          const stub = sinon.stub(Bitstring, "toText").throws(error);

          try {
            const result = catchThroughCallback(() => Type.bitstring("a"));

            assert.strictEqual(seen, error);
            assert.strictEqual(result, error);
          } finally {
            stub.restore();
          }
        });

        it("an error of Elixir code stays as it is", () => {
          const result = catchThroughCallback(() =>
            Interpreter.raiseArgumentError("my message"),
          );

          assert.isTrue(HologramBoxedError.is(result));
          assert.strictEqual(seen, result);
          assert.include(result.message, "(ArgumentError) my message");
        });

        it("a JS error is the original in JS, and the same boxed error after it", () => {
          const {innerError, outerError} = throwInJs(original);

          assert.strictEqual(seen, original);
          assertOriginal(innerError);
          assert.strictEqual(outerError, innerError);
        });

        it("a thrown plain object is the original in JS, and the same boxed error after it", () => {
          const value = {code: 404};
          const {innerError, outerError} = throwInJs(value);

          assert.strictEqual(seen, value);
          assert.strictEqual(outerError, innerError);
        });

        it("a thrown primitive is the original in JS, and wrapped again after it", () => {
          const {innerError, outerError} = throwInJs("my text");

          assert.strictEqual(seen, "my text");
          assertJsError(outerError, null, "my text");
          assert.notStrictEqual(outerError, innerError);
        });

        it("a getter that throws in an arg", () => {
          const arg = {
            get a() {
              return throwOriginal();
            },
          };

          const result = catchThroughCallback(() => Type.nil(), arg);

          assert.strictEqual(seen, original);
          assertOriginal(result);
        });

        it("a global in the result whose getter throws", () => {
          const result = catchThroughCallback(() =>
            Type.atom("__throwingGetter__"),
          );

          assert.strictEqual(seen, original);
          assertOriginal(result);
          assert.isTrue(Object.hasOwn(result, "message"));
        });

        it("has its report and stacktrace, with the line it was raised at, under a catcher that puts reports off", () => {
          const frame = {
            module: "MyPage",
            moduleIsAtom: false,
            function: "my_fun",
            arityOrArgs: 0,
            file: "my_page.ex",
            line: 10,
            errorInfo: null,
            hidden: false,
          };

          const callback = unbox(
            callbackFun(() => Type.atom("__throwingGetter__")),
            callerModule,
          );

          HologramBoxedError.deferring = true;
          CallStack.push(frame);

          try {
            assert.strictEqual(
              catchThrown(() => callback(1)),
              original,
            );
            assert.isTrue(HologramBoxedError.deferring);
          } finally {
            CallStack.pop();
            HologramBoxedError.deferring = false;
          }

          // The code that called the callback runs on
          frame.line = 99;

          const error = JsError.takePassedError(original);

          assert.isTrue(Object.hasOwn(error, "message"));
          assert.include(error.message, "my_page.ex:10:");
          // The overlay reads the frames, not the message
          assert.equal(error.stacktrace.at(-1).line, 10);
          assert.strictEqual(error.cause, original);
        });
      });
    });
  });
});
