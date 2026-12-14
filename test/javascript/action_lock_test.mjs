"use strict";

import {
  assert,
  contextFixture,
  defineRuntimeGlobals,
  setDataLayer,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionLock from "../../assets/js/action_lock.mjs";
import Batches from "../../assets/js/batches.mjs";
import Bitstring from "../../assets/js/bitstring.mjs";
import Erlang from "../../assets/js/erlang/erlang.mjs";
import Erlang_Binary from "../../assets/js/erlang/binary.mjs";
import Erlang_Lists from "../../assets/js/erlang/lists.mjs";
import Erlang_Maps from "../../assets/js/erlang/maps.mjs";
import Erlang_Sets from "../../assets/js/erlang/sets.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// What the promise start returns has come to once every microtask has run, before the next
// macrotask. The macrotask's timer is set before start runs, so a timer start sets itself can't
// settle the promise in time.
const outcomeWithinMicrotasks = async (start) => {
  const nextMacrotask = waitForEventLoop();
  let outcome = "pending";

  Promise.resolve(start()).then(
    () => (outcome = "resolved"),
    (error) => (outcome = error),
  );

  await nextMacrotask;

  return outcome;
};

// A promise a test settles when it chooses to.
const pendingPromise = () => {
  let settle, fail;

  const promise = new Promise((resolve, reject) => {
    settle = resolve;
    fail = reject;
  });

  return {fail, promise, settle};
};

describe("ActionLock", () => {
  beforeEach(() => {
    ActionLock.reset();
    Batches.reset();
    setDataLayer();
  });

  afterEach(() => {
    ActionLock.reset();
    Batches.reset();
    Hologram.dataLayer = null;
  });

  describe("acquire()", () => {
    it("holds the lock", () => {
      ActionLock.acquire();

      assert.isTrue(ActionLock.isHeld());
    });

    it("answers a token of an action that hasn't ended, with no batch yet", () => {
      const token = ActionLock.acquire();

      assert.isNull(token.batch);
      assert.isFalse(token.isEnded);
    });
  });

  describe("end()", () => {
    it("releases the lock", () => {
      const lock = ActionLock.acquire();

      ActionLock.end(lock);

      assert.isFalse(ActionLock.isHeld());
    });

    // A stop at Task.await/1 and the end of the same action can both release, and the second one
    // must not take the lock from the action that holds it by then.
    it("leaves the lock alone when another action holds it", () => {
      const first = ActionLock.acquire();
      ActionLock.end(first);

      ActionLock.acquire();
      ActionLock.end(first);

      assert.isTrue(ActionLock.isHeld());
    });

    it("hands the lock to the action waiting to resume, with its batch in the slot", async () => {
      const task = pendingPromise();

      const first = ActionLock.acquire();
      first.batch = Batches.open("first");

      const resumed = ActionLock.suspend(task.promise);
      await Promise.resolve();

      const second = ActionLock.acquire();
      second.batch = Batches.open("second");

      task.settle("done");
      await Promise.resolve();

      assert.strictEqual(Batches.current(), second.batch);

      Batches.close(second.batch);
      ActionLock.end(second);

      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), first.batch);
      assert.equal(await resumed, "done");
    });
  });

  describe("suspend()", () => {
    it("answers the promise itself outside an action", () => {
      const promise = Promise.resolve();

      assert.strictEqual(ActionLock.suspend(promise), promise);
    });

    // The code that called a callback awaiting a task can still give the stop up in the same run.
    it("takes effect in the next microtask", async () => {
      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      ActionLock.suspend(pendingPromise().promise);

      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);

      await Promise.resolve();

      assert.isFalse(ActionLock.isHeld());
      assert.isNull(Batches.current());
    });

    it("resumes with the lock and the batch once the task settles", async () => {
      const task = pendingPromise();

      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      const resumed = ActionLock.suspend(task.promise);
      await Promise.resolve();

      task.settle("done");

      assert.equal(await resumed, "done");
      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);
    });

    // So that the action's rescue writes to its own batch.
    it("takes the lock and the batch back before a task that failed raises", async () => {
      const task = pendingPromise();

      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      const resumed = ActionLock.suspend(task.promise);
      await Promise.resolve();

      task.fail(new Error("boom"));

      let caught;

      try {
        await resumed;
      } catch (error) {
        caught = error;
      }

      assert.equal(caught.message, "boom");
      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);
    });

    it("waits while another action holds the lock", async () => {
      const task = pendingPromise();

      const first = ActionLock.acquire();
      first.batch = Batches.open("first");

      const resumed = ActionLock.suspend(task.promise);
      await Promise.resolve();

      const second = ActionLock.acquire();
      second.batch = Batches.open("second");

      task.settle("done");

      assert.equal(await outcomeWithinMicrotasks(() => resumed), "pending");
      assert.strictEqual(Batches.current(), second.batch);
    });

    // Awaiting a task twice takes nothing out of the promise registry, so this is what Task.await/1
    // hands over the second time. The action goes on to raise, and it can only drop its own writes
    // if it still holds its batch.
    it("changes nothing when there is nothing to await", async () => {
      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      assert.throw(() => ActionLock.suspend(null), TypeError);

      await Promise.resolve();

      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);
    });

    // An action that has ended never resumes: it would put an ended batch back in the slot.
    it("never resumes an action that has ended", async () => {
      const task = pendingPromise();
      const lock = ActionLock.acquire();

      const resumed = ActionLock.suspend(task.promise);
      await Promise.resolve();

      ActionLock.end(lock);
      task.settle("done");

      assert.equal(await outcomeWithinMicrotasks(() => resumed), "pending");
      assert.isFalse(ActionLock.isHeld());
    });

    it("never resumes an action that ended before the stop took effect", async () => {
      const task = pendingPromise();
      const lock = ActionLock.acquire();

      const resumed = ActionLock.suspend(task.promise);
      ActionLock.end(lock);

      const other = ActionLock.acquire();
      task.settle("done");

      assert.equal(await outcomeWithinMicrotasks(() => resumed), "pending");

      ActionLock.end(other);

      assert.isFalse(ActionLock.isHeld());
    });
  });

  describe("abandonSuspensions()", () => {
    // A callback that awaits a task, called by code that can't wait for it, which raises the
    // can't-wait error next.
    it("leaves the lock and the batch to the action", async () => {
      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      const mark = ActionLock.mark();
      ActionLock.suspend(pendingPromise().promise);
      ActionLock.abandonSuspensions(mark);

      await Promise.resolve();

      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);
    });

    it("never resumes the code that stopped", async () => {
      const task = pendingPromise();
      ActionLock.acquire();

      const mark = ActionLock.mark();
      const resumed = ActionLock.suspend(task.promise);
      ActionLock.abandonSuspensions(mark);

      task.settle("done");

      assert.equal(await outcomeWithinMicrotasks(() => resumed), "pending");
    });

    // An action that stopped earlier in the same run, like one a script dispatched before calling
    // the code that raises. Given up, it would never resume and would keep the lock for good.
    it("leaves a stop made before the mark alone", async () => {
      const task = pendingPromise();

      const lock = ActionLock.acquire();
      lock.batch = Batches.open("todos");

      const resumed = ActionLock.suspend(task.promise);

      const givenUpTask = pendingPromise();

      const mark = ActionLock.mark();
      const givenUp = ActionLock.suspend(givenUpTask.promise);
      ActionLock.abandonSuspensions(mark);

      await Promise.resolve();

      assert.isFalse(ActionLock.isHeld());

      task.settle("done");

      assert.equal(await resumed, "done");

      givenUpTask.settle("done");

      assert.equal(await outcomeWithinMicrotasks(() => givenUp), "pending");
      assert.isTrue(ActionLock.isHeld());
      assert.strictEqual(Batches.current(), lock.batch);
    });

    it("leaves a stop that has taken effect alone", async () => {
      const task = pendingPromise();
      ActionLock.acquire();

      const resumed = ActionLock.suspend(task.promise);
      await Promise.resolve();

      ActionLock.abandonSuspensions(ActionLock.mark());
      task.settle("done");

      assert.equal(await resumed, "done");
    });
  });

  describe("mark()", () => {
    it("counts the stops that haven't taken effect", async () => {
      ActionLock.acquire();
      ActionLock.suspend(pendingPromise().promise);

      assert.equal(ActionLock.mark(), 1);

      await Promise.resolve();

      assert.equal(ActionLock.mark(), 0);
    });
  });

  describe("reset()", () => {
    it("frees the lock", () => {
      ActionLock.acquire();

      ActionLock.reset();

      assert.isFalse(ActionLock.isHeld());
    });

    it("keeps a stop made before it from resuming", async () => {
      const task = pendingPromise();

      ActionLock.acquire();
      const resumed = ActionLock.suspend(task.promise);

      await Promise.resolve();

      ActionLock.reset();
      task.settle("value");

      assert.equal(await outcomeWithinMicrotasks(() => resumed), "pending");
      assert.isFalse(ActionLock.isHeld());
    });

    it("leaves a stop made after it to resume", async () => {
      const task = pendingPromise();

      ActionLock.reset();
      ActionLock.acquire();
      const resumed = ActionLock.suspend(task.promise);

      await Promise.resolve();

      task.settle("value");

      assert.equal(await outcomeWithinMicrotasks(() => resumed), "resolved");
      assert.isTrue(ActionLock.isHeld());
    });
  });

  // The lock is held across every await of waiting code other than Task.await/1, which is only
  // sound while such an await settles within microtasks. Every promise from outside comes through
  // Task.await/1, so what's left are the interpreter's waiting helpers and the async versions of
  // the ports: given settled inputs, each one settles before the next macrotask. A helper or a
  // port of any module added without an entry here fails the coverage tests.
  describe("the waiting code it is held across", () => {
    const one = Type.integer(1);
    const two = Type.integer(2);
    const list = Type.list([one, two]);

    const map = Type.map([
      [Type.atom("a"), one],
      [Type.atom("b"), two],
    ]);

    const set = Erlang_Sets["from_list/2"](
      list,
      Type.keywordList([[Type.atom("version"), two]]),
    );

    // A callback whose body waits, as a closure in waiting code does, and answers at once.
    const callback = (paramNames, body) =>
      Type.anonymousFunction(
        paramNames.length,
        [
          {
            params: (_context) =>
              paramNames.map((name) => Type.variablePattern(name)),
            guards: [],
            body: async (context) => body(context),
          },
        ],
        contextFixture(),
      );

    const lessOrEqual = callback(["a", "b"], (context) =>
      Erlang["=</2"](context.vars.a, context.vars.b),
    );

    const truthy = (names) => callback(names, () => Type.boolean(true));
    const first = (names) =>
      callback(names, (context) => context.vars[names[0]]);
    const last = (names) =>
      callback(names, (context) => context.vars[names.at(-1)]);

    const ports = {
      Erlang: {
        "apply@async/2": () => [first(["a"]), Type.list([one])],
      },
      Erlang_Binary: {
        "replace@async/3": () => [
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          first(["matched"]),
        ],
        "replace@async/4": () => [
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          first(["matched"]),
          Type.list([Type.atom("global")]),
        ],
      },
      Erlang_Lists: {
        "all@async/2": () => [truthy(["x"]), list],
        "any@async/2": () => [truthy(["x"]), list],
        "filter@async/2": () => [truthy(["x"]), list],
        "flatmap@async/2": () => [
          callback(["x"], (context) => Type.list([context.vars.x])),
          list,
        ],
        "foldl@async/3": () => [last(["x", "acc"]), one, list],
        "foldr@async/3": () => [last(["x", "acc"]), one, list],
        "foreach@async/2": () => [first(["x"]), list],
        "map@async/2": () => [first(["x"]), list],
        "mapfoldl@async/3": () => [
          callback(["x", "acc"], (context) =>
            Type.tuple([context.vars.x, context.vars.acc]),
          ),
          one,
          list,
        ],
        "sort@async/2": () => [lessOrEqual, list],
      },
      Erlang_Maps: {
        "fold@async/3": () => [last(["k", "v", "acc"]), one, map],
        "intersect_with@async/3": () => [last(["k", "v1", "v2"]), map, map],
        "map@async/2": () => [last(["k", "v"]), map],
        "merge_with@async/3": () => [last(["k", "v1", "v2"]), map, map],
      },
      Erlang_Sets: {
        "filter@async/2": () => [truthy(["x"]), set],
        "fold@async/3": () => [last(["x", "acc"]), one, set],
      },
    };

    const portModules = {
      Erlang,
      Erlang_Binary,
      Erlang_Lists,
      Erlang_Maps,
      Erlang_Sets,
    };

    const generator = () => ({
      type: "generator",
      match: Type.variablePattern("x"),
      guards: [],
      body: async (_context) => list,
    });

    const helpers = {
      asyncCallAnonymousFunction: () => [first(["x"]), [one]],
      asyncCallNamedFunction: () => [
        Type.alias("Aaa.Bbb"),
        Type.atom("my_fun"),
        Type.list([one]),
        contextFixture(),
      ],
      asyncCase: () => [
        one,
        [{match: one, guards: [], body: async (_context) => two}],
        contextFixture(),
      ],
      asyncComprehension: () => [
        [generator()],
        Type.list(),
        false,
        async (context) => context.vars.x,
        contextFixture(),
      ],
      asyncComprehensionReduce: () => [
        [generator()],
        one,
        [
          {
            match: Type.variablePattern("acc"),
            guards: [],
            body: async (context) => context.vars.acc,
          },
        ],
        contextFixture(),
      ],
      asyncCond: () => [
        [
          {
            condition: async (_context) => Type.boolean(true),
            body: async (_context) => one,
          },
        ],
        contextFixture(),
      ],
      asyncDotOperator: () => [Type.alias("Aaa.Bbb"), Type.atom("my_fun")],
      asyncTry: () => [
        async (_context) => one,
        [],
        [],
        [],
        null,
        contextFixture(),
      ],
      asyncWith: () => [
        (context) => context.vars.x,
        [
          {
            match: Type.variablePattern("x"),
            guards: [],
            expression: async (_context) => one,
          },
        ],
        [],
        contextFixture(),
      ],
    };

    // Every module of ported functions the runtime defines, leaving out the compiled module the
    // helpers' cases call, whose waiting copies are code like any action's.
    // Only Erlang modules hold async ports. Every Elixir function has an @async alias, so the
    // Elixir modules other test files define would count here.
    const portModuleNames = () =>
      Object.getOwnPropertyNames(globalThis).filter(
        (name) =>
          /^Erlang(_|$)/.test(name) &&
          typeof globalThis[name] === "object" &&
          globalThis[name] !== null,
      );

    let prevIntoFun, prevToListFun;

    beforeEach(() => {
      // def my_fun(x), do: x - and def my_fun, do: 1 - both with waiting copies.
      for (const arity of [0, 1]) {
        const clauses = [
          {
            params: (_context) =>
              arity === 0 ? [] : [Type.variablePattern("x")],
            guards: [],
            body: async (context) => context.vars.x ?? one,
          },
        ];

        Interpreter.defineElixirFunction(
          "Aaa.Bbb",
          "my_fun",
          arity,
          "public",
          clauses,
        );

        Interpreter.defineElixirFunctionCopy(
          "Aaa.Bbb",
          "my_fun",
          arity,
          "public",
          clauses,
        );
      }

      prevIntoFun = globalThis.Elixir_Enum["into/2"];
      globalThis.Elixir_Enum["into/2"] = (enumerable, _collectable) =>
        enumerable;

      prevToListFun = globalThis.Elixir_Enum["to_list/1"];
      globalThis.Elixir_Enum["to_list/1"] = (enumerable) => enumerable;
    });

    afterEach(() => {
      delete globalThis.Elixir_Aaa_Bbb;
      globalThis.Elixir_Enum["into/2"] = prevIntoFun;
      globalThis.Elixir_Enum["to_list/1"] = prevToListFun;
    });

    it("lists every waiting helper of the interpreter and every async port", () => {
      assert.deepStrictEqual(
        Object.getOwnPropertyNames(Interpreter)
          .filter((name) => name.startsWith("async"))
          .sort(),
        Object.keys(helpers).sort(),
      );

      const asyncPorts = portModuleNames().flatMap((moduleName) =>
        Object.keys(globalThis[moduleName])
          .filter((key) => key.includes("@async/"))
          .map((key) => `${moduleName}.${key}`),
      );

      const listed = Object.entries(ports).flatMap(([moduleName, cases]) =>
        Object.keys(cases).map((key) => `${moduleName}.${key}`),
      );

      assert.deepStrictEqual(asyncPorts.sort(), listed.sort());
    });

    // Its decompression reads a stream, which settles over macrotasks: an action that calls it
    // through code the compiler can't follow, like apply/3, holds the lock until it is done.
    it("lists every port that is itself an async function", () => {
      const asyncFunctionPorts = portModuleNames().flatMap((moduleName) =>
        Object.entries(globalThis[moduleName])
          .filter(
            ([key, value]) =>
              !key.includes("@async/") &&
              value?.constructor?.name === "AsyncFunction",
          )
          .map(([key, _value]) => `${moduleName}.${key}`),
      );

      assert.deepStrictEqual(asyncFunctionPorts, ["Erlang.binary_to_term/1"]);
    });

    for (const [name, args] of Object.entries(helpers)) {
      it(`Interpreter.${name}() settles within microtasks`, async () => {
        assert.equal(
          await outcomeWithinMicrotasks(() => Interpreter[name](...args())),
          "resolved",
        );
      });
    }

    for (const [moduleName, moduleCases] of Object.entries(ports)) {
      for (const [key, args] of Object.entries(moduleCases)) {
        it(`${moduleName}["${key}"] settles within microtasks`, async () => {
          const port = portModules[moduleName][key];

          assert.equal(
            await outcomeWithinMicrotasks(() => port(...args())),
            "resolved",
          );
        });
      }
    }
  });
});
