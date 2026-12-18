"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertCallbackCantWaitError,
  asyncFunFixture,
  waitingFunFixture,
  buildErlangErrorMsg,
  buildFunctionClauseErrorMsg,
  callsInOrder,
  catchAsync,
  contextFixture,
  defineRuntimeGlobals,
  freeze,
  syncFunFixture,
} from "../support/helpers.mjs";

import Erlang_Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Sets from "../../../assets/js/erlang/sets.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atomAbc = freeze(Type.atom("abc"));
const emptyList = freeze(Type.list());
const integer1 = freeze(Type.integer(1));
const integer2 = freeze(Type.integer(2));
const integer3 = freeze(Type.integer(3));

// A version 2 set is a map with the elements as keys and empty lists as values.
const buildSet = (elements) =>
  Type.map(elements.map((element) => [element, emptyList]));

const emptySet = freeze(buildSet([]));
const set123 = freeze(buildSet([integer1, integer2, integer3]));

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/sets_test.exs
// Always update both together.

function errorFrame(module, functionName, args) {
  return {
    module,
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo: null,
  };
}

describe("Erlang_Sets", () => {
  describe("filter/2", () => {
    const filter_2 = Erlang_Sets["filter/2"];

    const fun = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("elem")],
          guards: [],
          body: (context) => {
            return Erlang[">/2"](context.vars.elem, integer2);
          },
        },
      ],
      contextFixture(),
    );

    it("filters elements from a non-empty set", () => {
      const result = filter_2(fun, set123);

      assert.deepStrictEqual(result, buildSet([integer3]));
    });

    it("returns an empty set if the predicate filters out all elements", () => {
      const filterAllFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(10));
            },
          },
        ],
        contextFixture(),
      );

      const result = filter_2(filterAllFun, set123);

      assert.deepStrictEqual(result, emptySet);
    });

    it("returns the same set if the predicate matches all elements", () => {
      const matchAllFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(0));
            },
          },
        ],
        contextFixture(),
      );

      const result = filter_2(matchAllFun, set123);

      assert.deepStrictEqual(result, set123);
    });

    it("filters elements from an empty set", () => {
      const result = filter_2(fun, emptySet);

      assert.deepStrictEqual(result, emptySet);
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", () => {
      const expectedMsg = buildFunctionClauseErrorMsg(":sets.filter/2", [
        Type.atom("invalid"),
        set123,
      ]);

      assertBoxedError(
        () => filter_2(Type.atom("invalid"), set123),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with wrong arity", () => {
      const wrongArityFun = Type.anonymousFunction(
        2,
        [
          {
            params: (_context) => [
              Type.variablePattern("x"),
              Type.variablePattern("y"),
            ],
            guards: [],
            body: (context) => {
              return Erlang["==/2"](context.vars.x, context.vars.y);
            },
          },
        ],
        contextFixture(),
      );

      const expectedMsg = buildFunctionClauseErrorMsg(":sets.filter/2", [
        wrongArityFun,
        set123,
      ]);

      assertBoxedError(
        () => filter_2(wrongArityFun, set123),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("raises FunctionClauseError if the second argument is not a set", () => {
      const expectedMsg = buildFunctionClauseErrorMsg(":sets.filter/2", [
        fun,
        atomAbc,
      ]);

      assertBoxedError(
        () => filter_2(fun, atomAbc),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("raises ErlangError if the predicate does not return a boolean", () => {
      const badFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (_context) => {
              return Type.atom("not_a_boolean");
            },
          },
        ],
        contextFixture(),
      );

      const expectedMsg = buildErlangErrorMsg(`{:bad_filter, :not_a_boolean}`);

      assertBoxedError(
        () => filter_2(badFun, set123),
        "ErlangError",
        expectedMsg,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        filter_2(atomAbc, set123);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("sets", "filter", Type.list([atomAbc, set123])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.boolean(true));

      assertCallbackCantWaitError(() => Erlang_Sets["filter/2"](fun, set123));
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("filter@async/2", () => {
    const filter = Erlang_Sets["filter@async/2"];

    const body = (context) => Erlang_Erlang[">/2"](context.vars.elem, integer1);

    const expected = buildSet([integer2, integer3]);

    it("filters empty set", async () => {
      const fun = asyncFunFixture(["elem"], body);

      assert.deepStrictEqual(await filter(fun, emptySet), emptySet);
    });

    it("filters non-empty set with a callback that returns a value", async () => {
      const fun = syncFunFixture(["elem"], body);

      assert.deepStrictEqual(await filter(fun, set123), expected);
    });

    it("waits for each callback that returns a promise", async () => {
      const calls = [];
      const fun = asyncFunFixture(["elem"], body, calls);

      assert.deepStrictEqual(await filter(fun, set123), expected);
      assert.deepStrictEqual(
        calls,
        callsInOrder([integer1, integer2, integer3]),
      );
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function with arity 1", async () => {
      const fun = asyncFunFixture(["x", "y"], body);

      await assertBoxedErrorAsync(
        () => filter(fun, set123),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":sets.filter/2", [fun, set123]),
      );
    });

    it("raises FunctionClauseError if the second argument is not a set", async () => {
      const fun = asyncFunFixture(["elem"], body);

      await assertBoxedErrorAsync(
        () => filter(fun, atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":sets.filter/2", [fun, atomAbc]),
      );
    });

    it("raises ErlangError at the first callback that resolves to a non-boolean", async () => {
      const calls = [];

      const fun = asyncFunFixture(
        ["elem"],
        (_context) => Type.atom("not_a_boolean"),
        calls,
      );

      await assertBoxedErrorAsync(
        () => filter(fun, set123),
        "ErlangError",
        buildErlangErrorMsg("{:bad_filter, :not_a_boolean}"),
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1]));
    });

    it("error frame carries args", async () => {
      const fun = asyncFunFixture(["elem"], body);
      const caught = await catchAsync(() => filter(fun, atomAbc));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("sets", "filter", Type.list([fun, atomAbc])),
      ]);
    });
  });
});
