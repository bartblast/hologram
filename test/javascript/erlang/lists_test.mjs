"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertBoxedFalse,
  assertBoxedStrictEqual,
  assertBoxedTrue,
  assertCallbackCantWaitError,
  asyncFunFixture,
  waitingFunFixture,
  buildArgumentErrorMsg,
  buildCaseClauseErrorMsg,
  buildErlangErrorMsg,
  buildFunctionClauseErrorMsg,
  buildMatchErrorMsg,
  buildMultiArgumentErrorMsg,
  callsInOrder,
  catchAsync,
  contextFixture,
  DEEP_NESTING,
  deepCharDataFixture,
  defineRuntimeGlobals,
  syncFunFixture,
} from "../support/helpers.mjs";

import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atomA = Type.atom("a");
const atomAbc = Type.atom("abc");
const atomB = Type.atom("b");
const atomC = Type.atom("c");
const atomD = Type.atom("d");
const atomE = Type.atom("e");
const atomF = Type.atom("f");
const atomG = Type.atom("g");
const atomH = Type.atom("h");
const atomI = Type.atom("i");
const atomX = Type.atom("x");

const emptyList = Type.list();
const float1 = Type.float(1.0);
const float2 = Type.float(2.0);
const float3 = Type.float(3.0);

const funArity2 = Type.anonymousFunction(
  2,
  [
    {
      params: (_context) => [
        Type.variablePattern("x"),
        Type.variablePattern("y"),
      ],
      guards: [],
      body: (context) => {
        return Erlang["+/2"](context.vars.x, context.vars.y);
      },
    },
  ],
  contextFixture(),
);

const improperList = Type.improperList([
  Type.integer(1),
  Type.integer(2),
  Type.integer(3),
]);

const integer0 = Type.integer(0);
const integer1 = Type.integer(1);
const integer2 = Type.integer(2);
const integer3 = Type.integer(3);
const integer4 = Type.integer(4);
const integer5 = Type.integer(5);

const properList = Type.list([
  Type.integer(1),
  Type.integer(2),
  Type.integer(3),
]);

const list1 = Type.list([Type.integer(1)]);
const list2 = Type.list([Type.integer(1), Type.integer(2)]);
const list3 = Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]);

const tupleX = Type.tuple([atomX]);

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/lists_test.exs
// Always update both together.

function errorFrame(module, functionName, args, errorInfo = null) {
  return {
    module,
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo,
  };
}

const funArity1 = syncFunFixture(["x"], (context) => context.vars.x);

// Pairs keyed by integer, with ties, for checking the order sorts put equal
// elements in.
const keyedPairsWithTies = Type.list([
  Type.tuple([integer1, atomA]),
  Type.tuple([integer0, atomB]),
  Type.tuple([integer1, atomC]),
  Type.tuple([integer0, atomD]),
  Type.tuple([integer1, atomE]),
]);

const ertsErrorInfo = () =>
  Type.map([[Type.atom("module"), Type.atom("erl_erts_errors")]]);

const stdlibErrorInfo = () =>
  Type.map([[Type.atom("module"), Type.atom("erl_stdlib_errors")]]);

describe("Erlang_Lists", () => {
  describe("all/2", () => {
    const all = Erlang_Lists["all/2"];

    it("returns false if the first item in the list results in false", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(1));
            },
          },
        ],
        contextFixture(),
      );

      const result = all(fun, list);

      assertBoxedFalse(result);
    });

    it("returns false if the middle item in the list results in false", () => {
      const list = Type.list([
        Type.integer(5),
        Type.integer(4),
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(1));
            },
          },
        ],
        contextFixture(),
      );

      const result = all(fun, list);

      assertBoxedFalse(result);
    });

    it("returns false if the last item in the list results in false", () => {
      const list = Type.list([
        Type.integer(5),
        Type.integer(4),
        Type.integer(3),
        Type.integer(2),
        Type.integer(1),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(1));
            },
          },
        ],
        contextFixture(),
      );

      const result = all(fun, list);

      assertBoxedFalse(result);
    });

    it("returns true if all items result in true when supplied to the anonymous function", () => {
      const list = Type.list([
        Type.integer(5),
        Type.integer(4),
        Type.integer(3),
        Type.integer(2),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(1));
            },
          },
        ],
        contextFixture(),
      );

      const result = all(fun, list);

      assertBoxedTrue(result);
    });

    it("returns true for empty list", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(1));
            },
          },
        ],
        contextFixture(),
      );

      const result = all(fun, emptyList);

      assertBoxedTrue(result);
    });

    it("returns false for an improper list if the function returns false before reaching the improper tail", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.matchPlaceholder()],
            guards: [],
            body: (_context) => {
              return Type.boolean(false);
            },
          },
        ],
        contextFixture(),
      );

      const result = all(fun, list);

      assertBoxedFalse(result);
    });

    it("raises FunctionClauseError if the first arg is not an anonymous function", () => {
      assertBoxedError(
        () => all(Type.atom("not_function"), properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.all/2", [
          Type.atom("not_function"),
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the first arg is an anonymous function with arity different than 1", () => {
      const fun = Type.anonymousFunction(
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

      assertBoxedError(
        () => all(fun, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.all/2", [fun, properList]),
      );
    });

    it("raises CaseClauseError if the second argument is not a list", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(1));
            },
          },
        ],
        contextFixture(),
      );

      assertBoxedError(
        () => all(fun, Type.atom("abc")),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("abc")),
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list", () => {
      const fun = Type.anonymousFunction(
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

      assertBoxedError(
        () => all(fun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.all_1/2", [fun, Type.integer(3)]),
      );
    });

    it("error frame carries args", () => {
      const list = Type.list([integer1]);

      let caught;

      try {
        all(atomAbc, list);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "all", Type.list([atomAbc, list])),
      ]);
    });

    it("error frame carries the improper tail in args", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (_context) => Type.boolean(true),
          },
        ],
        contextFixture(),
      );

      let caught;

      try {
        all(fun, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "all_1", Type.list([fun, integer3])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.boolean(true));

      assertCallbackCantWaitError(() =>
        Erlang_Lists["all/2"](fun, Type.list([Type.integer(1)])),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("all@async/2", () => {
    const all = Erlang_Lists["all@async/2"];
    const calls = [];

    const isOdd = (context) =>
      Type.boolean(Type.integerToNumber(context.vars.x) % 2 === 1);

    const fun = syncFunFixture(["x"], isOdd);
    const asyncFun = asyncFunFixture(["x"], isOdd, calls);
    const asyncTrueFun = asyncFunFixture(
      ["x"],
      () => Type.boolean(true),
      calls,
    );

    beforeEach(() => {
      calls.length = 0;
    });

    it("returns true for empty list", async () => {
      assertBoxedTrue(await all(asyncFun, emptyList));
    });

    it("returns false with a callback that returns a value", async () => {
      assertBoxedFalse(await all(fun, list2));
    });

    it("waits for each callback that returns a promise, in order", async () => {
      assertBoxedTrue(await all(asyncTrueFun, properList));

      assert.deepStrictEqual(
        calls,
        callsInOrder([integer1, integer2, integer3]),
      );
    });

    it("stops at the first callback that resolves to false", async () => {
      assertBoxedFalse(await all(asyncFun, properList));

      assert.deepStrictEqual(calls, callsInOrder([integer1, integer2]));
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      await assertBoxedErrorAsync(
        () => all(atomAbc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.all/2", [atomAbc, properList]),
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", async () => {
      await assertBoxedErrorAsync(
        () => all(funArity2, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.all/2", [funArity2, properList]),
      );
    });

    it("raises CaseClauseError if the second argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => all(asyncFun, atomAbc),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomAbc),
      );
    });

    it("raises FunctionClauseError after the proper part if the second argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => all(asyncTrueFun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.all_1/2", [asyncTrueFun, integer3]),
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1, integer2]));
    });

    it("error frame carries args", async () => {
      const caught = await catchAsync(() => all(atomAbc, properList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "all", Type.list([atomAbc, properList])),
      ]);
    });

    it("error frame carries the improper tail in args", async () => {
      const caught = await catchAsync(() => all(asyncTrueFun, improperList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "all_1", Type.list([asyncTrueFun, integer3])),
      ]);
    });
  });

  describe("any/2", () => {
    const any = Erlang_Lists["any/2"];

    it("returns true if the first item in the list results in true", () => {
      const list = Type.list([
        Type.integer(3),
        Type.integer(1),
        Type.integer(2),
        Type.integer(0),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(2));
            },
          },
        ],
        contextFixture(),
      );
      const result = any(fun, list);

      assertBoxedTrue(result);
    });

    it("returns true if the middle item in the list results in true", () => {
      const list = Type.list([
        Type.integer(0),
        Type.integer(1),
        Type.integer(3),
        Type.integer(2),
        Type.integer(0),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(2));
            },
          },
        ],
        contextFixture(),
      );
      const result = any(fun, list);

      assertBoxedTrue(result);
    });

    it("returns true if the last item in the list results in true", () => {
      const list = Type.list([
        Type.integer(0),
        Type.integer(1),
        Type.integer(0),
        Type.integer(2),
        Type.integer(3),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(2));
            },
          },
        ],
        contextFixture(),
      );
      const result = any(fun, list);

      assertBoxedTrue(result);
    });

    it("returns false if none of the items results in true when supplied to the anonymous function", () => {
      const list = Type.list([
        Type.integer(0),
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(5));
            },
          },
        ],
        contextFixture(),
      );
      const result = any(fun, list);

      assertBoxedFalse(result);
    });

    it("returns false for empty list", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(2));
            },
          },
        ],
        contextFixture(),
      );
      const result = any(fun, emptyList);

      assertBoxedFalse(result);
    });

    it("returns true for an improper list if the function returns true before reaching the improper tail", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.matchPlaceholder()],
            guards: [],
            body: (_context) => {
              return Type.boolean(true);
            },
          },
        ],
        contextFixture(),
      );

      const result = any(fun, list);

      assertBoxedTrue(result);
    });

    it("raises FunctionClauseError if the first arg is not an anonymous function", () => {
      assertBoxedError(
        () => any(Type.atom("abc"), properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.any/2", [
          Type.atom("abc"),
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the first arg is an anonymous function with arity different than 1", () => {
      assertBoxedError(
        () => any(funArity2, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.any/2", [funArity2, properList]),
      );
    });

    it("raises CaseClauseError if the second argument is not a list", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(2));
            },
          },
        ],
        contextFixture(),
      );

      assertBoxedError(
        () => any(fun, Type.atom("abc")),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("abc")),
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang[">/2"](context.vars.elem, Type.integer(2));
            },
          },
        ],
        contextFixture(),
      );

      assertBoxedError(
        () => any(fun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.any_1/2", [fun, Type.integer(3)]),
      );
    });

    it("error frame carries args", () => {
      const list = Type.list([integer1]);

      let caught;

      try {
        any(atomAbc, list);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "any", Type.list([atomAbc, list])),
      ]);
    });

    it("error frame carries the improper tail in args", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (_context) => Type.boolean(false),
          },
        ],
        contextFixture(),
      );

      let caught;

      try {
        any(fun, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "any_1", Type.list([fun, integer3])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.boolean(true));

      assertCallbackCantWaitError(() =>
        Erlang_Lists["any/2"](fun, Type.list([Type.integer(1)])),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("any@async/2", () => {
    const any = Erlang_Lists["any@async/2"];
    const calls = [];

    const isEven = (context) =>
      Type.boolean(Type.integerToNumber(context.vars.x) % 2 === 0);

    const fun = syncFunFixture(["x"], isEven);
    const asyncFun = asyncFunFixture(["x"], isEven, calls);

    const asyncFalseFun = asyncFunFixture(
      ["x"],
      () => Type.boolean(false),
      calls,
    );

    beforeEach(() => {
      calls.length = 0;
    });

    it("returns false for empty list", async () => {
      assertBoxedFalse(await any(asyncFun, emptyList));
    });

    it("returns true with a callback that returns a value", async () => {
      assertBoxedTrue(await any(fun, list2));
    });

    it("waits for each callback that returns a promise, in order", async () => {
      assertBoxedFalse(await any(asyncFalseFun, properList));

      assert.deepStrictEqual(
        calls,
        callsInOrder([integer1, integer2, integer3]),
      );
    });

    it("stops at the first callback that resolves to true", async () => {
      assertBoxedTrue(await any(asyncFun, properList));

      assert.deepStrictEqual(calls, callsInOrder([integer1, integer2]));
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      await assertBoxedErrorAsync(
        () => any(atomAbc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.any/2", [atomAbc, properList]),
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", async () => {
      await assertBoxedErrorAsync(
        () => any(funArity2, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.any/2", [funArity2, properList]),
      );
    });

    it("raises CaseClauseError if the second argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => any(asyncFun, atomAbc),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomAbc),
      );
    });

    it("raises FunctionClauseError after the proper part if the second argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => any(asyncFalseFun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.any_1/2", [
          asyncFalseFun,
          integer3,
        ]),
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1, integer2]));
    });

    it("error frame carries args", async () => {
      const caught = await catchAsync(() => any(atomAbc, properList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "any", Type.list([atomAbc, properList])),
      ]);
    });

    it("error frame carries the improper tail in args", async () => {
      const caught = await catchAsync(() => any(asyncFalseFun, improperList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "any_1", Type.list([asyncFalseFun, integer3])),
      ]);
    });
  });

  describe("duplicate/2", () => {
    const duplicate = Erlang_Lists["duplicate/2"];

    it("returns an empty list when N is 0", () => {
      const result = duplicate(integer0, atomA);

      assert.deepStrictEqual(result, emptyList);
    });

    it("returns a list with one element when N is 1", () => {
      const result = duplicate(integer1, atomA);

      assert.deepStrictEqual(result, Type.list([atomA]));
    });

    it("returns a list with N copies of the given element", () => {
      const result = duplicate(integer3, atomA);

      assert.deepStrictEqual(result, Type.list([atomA, atomA, atomA]));
    });

    it("raises FunctionClauseError if the first argument is not an integer", () => {
      assertBoxedError(
        () => duplicate(float1, atomB),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.duplicate/2", [float1, atomB]),
      );
    });

    it("raises FunctionClauseError if the first argument is a negative integer", () => {
      const negativeOne = Type.integer(-1);

      assertBoxedError(
        () => duplicate(negativeOne, atomB),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.duplicate/2", [negativeOne, atomB]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        duplicate(atomAbc, atomX);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "duplicate", Type.list([atomAbc, atomX])),
      ]);
    });
  });

  describe("filter/2", () => {
    const filter = Erlang_Lists["filter/2"];

    const fun = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("elem")],
          guards: [],
          body: (context) => {
            return Erlang[">/2"](context.vars.elem, Type.integer(1));
          },
        },
      ],
      contextFixture(),
    );

    it("empty list", () => {
      const result = filter(fun, Type.list());

      assert.deepStrictEqual(result, emptyList);
    });

    it("non-empty list", () => {
      const result = filter(fun, properList);

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(2), Type.integer(3)]),
      );
    });

    it("first arg is not an anonymous function", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.filter/2", [
        Type.atom("abc"),
        properList,
      ]);

      assertBoxedError(
        () => filter(Type.atom("abc"), properList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    // Client error message is intentionally different than server error message.
    it("first arg is an anonymous function with arity different than 1", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.filter/2", [
        funArity2,
        properList,
      ]);

      assertBoxedError(
        () => filter(funArity2, properList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("second arg is not a list", () => {
      const expectedMessage = buildErlangErrorMsg("{:bad_generator, :abc}");

      assertBoxedError(
        () => filter(fun, Type.atom("abc")),
        "ErlangError",
        expectedMessage,
      );
    });

    it("second arg is not a proper list", () => {
      const expectedMessage = buildErlangErrorMsg("{:bad_generator, 3}");

      assertBoxedError(
        () => filter(fun, improperList),
        "ErlangError",
        expectedMessage,
      );
    });

    it("filter fun doesn't return a boolean", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return Erlang["*/2"](Type.integer(2), context.vars.elem);
            },
          },
        ],
        contextFixture(),
      );

      const list = Type.list([
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
      ]);

      const expectedMessage = buildErlangErrorMsg("{:bad_filter, 4}");

      assertBoxedError(() => filter(fun, list), "ErlangError", expectedMessage);
    });

    it("error frame carries args", () => {
      const list = Type.list([integer1]);

      let caught;

      try {
        filter(atomAbc, list);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "filter", Type.list([atomAbc, list])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.boolean(true));

      assertCallbackCantWaitError(() =>
        Erlang_Lists["filter/2"](fun, Type.list([Type.integer(1)])),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("filter@async/2", () => {
    const filter = Erlang_Lists["filter@async/2"];
    const calls = [];

    const isOdd = (context) =>
      Type.boolean(Type.integerToNumber(context.vars.x) % 2 === 1);

    const fun = syncFunFixture(["x"], isOdd);
    const asyncFun = asyncFunFixture(["x"], isOdd, calls);

    beforeEach(() => {
      calls.length = 0;
    });

    it("filters empty list", async () => {
      assert.deepStrictEqual(await filter(asyncFun, emptyList), emptyList);
    });

    it("filters non-empty list with a callback that returns a value", async () => {
      assert.deepStrictEqual(
        await filter(fun, properList),
        Type.list([integer1, integer3]),
      );
    });

    it("waits for each callback that returns a promise, in order", async () => {
      assert.deepStrictEqual(
        await filter(asyncFun, properList),
        Type.list([integer1, integer3]),
      );

      assert.deepStrictEqual(
        calls,
        callsInOrder([integer1, integer2, integer3]),
      );
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      await assertBoxedErrorAsync(
        () => filter(atomAbc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.filter/2", [atomAbc, properList]),
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", async () => {
      await assertBoxedErrorAsync(
        () => filter(funArity2, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.filter/2", [funArity2, properList]),
      );
    });

    it("raises ErlangError if the second argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => filter(asyncFun, atomAbc),
        "ErlangError",
        buildErlangErrorMsg("{:bad_generator, :abc}"),
      );
    });

    it("raises ErlangError without calling the callback if the second argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => filter(asyncFun, improperList),
        "ErlangError",
        buildErlangErrorMsg("{:bad_generator, 3}"),
      );

      assert.deepStrictEqual(calls, []);
    });

    it("raises ErlangError if a callback resolves to a non-boolean", async () => {
      const badFun = asyncFunFixture(["x"], (context) => context.vars.x, calls);

      await assertBoxedErrorAsync(
        () => filter(badFun, properList),
        "ErlangError",
        buildErlangErrorMsg("{:bad_filter, 1}"),
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1]));
    });

    it("error frame carries args", async () => {
      const caught = await catchAsync(() => filter(atomAbc, properList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "filter", Type.list([atomAbc, properList])),
      ]);
    });
  });

  describe("flatmap/2", () => {
    const flatmap = Erlang_Lists["flatmap/2"];

    const fun = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("x")],
          guards: [],
          body: (context) => {
            return Type.list([
              context.vars.x,
              Erlang["*/2"](context.vars.x, Type.integer(10)),
            ]);
          },
        },
      ],
      contextFixture(),
    );

    it("returns empty list when given empty list", () => {
      const result = flatmap(fun, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("works with single element list", () => {
      const list = Type.list([integer1]);
      const result = flatmap(fun, list);
      const expected = Type.list([integer1, Type.integer(10)]);

      assert.deepStrictEqual(result, expected);
    });

    it("works with multiple element list", () => {
      const list = Type.list([integer1, integer2, integer3]);
      const result = flatmap(fun, list);

      const expected = Type.list([
        integer1,
        Type.integer(10),
        integer2,
        Type.integer(20),
        integer3,
        Type.integer(30),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns empty list when mapper returns empty lists", () => {
      const emptyFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.matchPlaceholder()],
            guards: [],
            body: (_context) => {
              return emptyList;
            },
          },
        ],
        contextFixture(),
      );

      const list = Type.list([integer1, integer2, integer3]);
      const result = flatmap(emptyFun, list);

      assert.deepStrictEqual(result, emptyList);
    });

    it("flattens only one level", () => {
      const nestedFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) => {
              return Type.list([Type.list([Type.list([context.vars.x])])]);
            },
          },
        ],
        contextFixture(),
      );

      const list = Type.list([integer1, integer2]);
      const result = flatmap(nestedFun, list);

      const expected = Type.list([
        Type.list([Type.list([integer1])]),
        Type.list([Type.list([integer2])]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.flatmap/2", [
        atomAbc,
        emptyList,
      ]);

      assertBoxedError(
        () => flatmap(atomAbc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.flatmap/2", [
        funArity2,
        emptyList,
      ]);

      assertBoxedError(
        () => flatmap(funArity2, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.flatmap_1/2",
        [fun, atomAbc],
      );

      assertBoxedError(
        () => flatmap(fun, atomAbc),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.flatmap_1/2",
        [fun, integer3],
      );

      assertBoxedError(
        () => flatmap(fun, improperList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises ArgumentError if the mapper does not return a proper list", () => {
      const badFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) => {
              return Erlang["*/2"](context.vars.x, Type.integer(10));
            },
          },
        ],
        contextFixture(),
      );

      const list = Type.list([integer1, integer2, integer3]);

      assertBoxedError(
        () => flatmap(badFun, list),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args", () => {
      const list = Type.list([integer1]);

      let caught;

      try {
        flatmap(atomAbc, list);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "flatmap", Type.list([atomAbc, list])),
      ]);
    });

    it("error frame carries args for a non-list second argument", () => {
      let caught;

      try {
        flatmap(fun, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "flatmap_1", Type.list([fun, atomAbc])),
      ]);
    });

    it("error frame carries the improper tail in args", () => {
      let caught;

      try {
        flatmap(fun, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "flatmap_1", Type.list([fun, integer3])),
      ]);
    });

    it("error frame carries the concat operands and error_info for a bad mapper result", () => {
      let caught;

      try {
        flatmap(
          Type.anonymousFunction(
            1,
            [
              {
                params: (_context) => [Type.variablePattern("x")],
                guards: [],
                body: (_context) => atomAbc,
              },
            ],
            contextFixture(),
          ),
          Type.list([integer1]),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "erlang",
          "++",
          Type.list([atomAbc, emptyList]),
          ertsErrorInfo(),
        ),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.list());

      assertCallbackCantWaitError(() =>
        Erlang_Lists["flatmap/2"](fun, Type.list([Type.integer(1)])),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("flatmap@async/2", () => {
    const flatmap = Erlang_Lists["flatmap@async/2"];
    const calls = [];

    const duplicate = (context) => Type.list([context.vars.x, context.vars.x]);

    const fun = syncFunFixture(["x"], duplicate);
    const asyncFun = asyncFunFixture(["x"], duplicate, calls);

    beforeEach(() => {
      calls.length = 0;
    });

    it("maps empty list", async () => {
      assert.deepStrictEqual(await flatmap(asyncFun, emptyList), emptyList);
    });

    it("maps non-empty list with a callback that returns a value", async () => {
      assert.deepStrictEqual(
        await flatmap(fun, list2),
        Type.list([integer1, integer1, integer2, integer2]),
      );
    });

    it("waits for each callback that returns a promise, in order", async () => {
      assert.deepStrictEqual(
        await flatmap(asyncFun, properList),
        Type.list([integer1, integer1, integer2, integer2, integer3, integer3]),
      );

      assert.deepStrictEqual(
        calls,
        callsInOrder([integer1, integer2, integer3]),
      );
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      await assertBoxedErrorAsync(
        () => flatmap(atomAbc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.flatmap/2", [atomAbc, properList]),
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", async () => {
      await assertBoxedErrorAsync(
        () => flatmap(funArity2, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.flatmap/2", [
          funArity2,
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => flatmap(asyncFun, atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.flatmap_1/2", [asyncFun, atomAbc]),
      );
    });

    it("raises FunctionClauseError without calling the callback if the second argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => flatmap(asyncFun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.flatmap_1/2", [asyncFun, integer3]),
      );

      assert.deepStrictEqual(calls, []);
    });

    it("raises ArgumentError after all callbacks if a callback resolves to a non-list", async () => {
      const badFun = asyncFunFixture(["x"], (context) => context.vars.x, calls);

      await assertBoxedErrorAsync(
        () => flatmap(badFun, list2),
        "ArgumentError",
        "argument error",
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1, integer2]));
    });

    it("error frame carries args", async () => {
      const caught = await catchAsync(() => flatmap(atomAbc, properList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "flatmap", Type.list([atomAbc, properList])),
      ]);
    });

    it("error frame carries the concat operands and error_info for a bad callback result", async () => {
      const badFun = asyncFunFixture(["x"], (_context) => atomAbc);
      const caught = await catchAsync(() => flatmap(badFun, list1));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "erlang",
          "++",
          Type.list([atomAbc, emptyList]),
          ertsErrorInfo(),
        ),
      ]);
    });
  });

  describe("flatten/1", () => {
    const flatten = Erlang_Lists["flatten/1"];

    it("works with empty list", () => {
      const result = flatten(emptyList);
      assert.deepStrictEqual(result, emptyList);
    });

    it("works with non-nested list", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);
      const result = flatten(list);

      assert.deepStrictEqual(result, list);
    });

    it("works with nested list", () => {
      const list = Type.list([
        Type.integer(1),
        Type.list([
          Type.integer(2),
          Type.list([Type.integer(3), Type.integer(4), Type.integer(5)]),
          Type.integer(6),
        ]),
        Type.integer(7),
      ]);

      const result = flatten(list);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("deeply nested list", () => {
      const result = flatten(deepCharDataFixture({leaf: integer3}));

      const expected = Type.list([
        ...Array(DEEP_NESTING).fill(integer1),
        integer3,
        ...Array(DEEP_NESTING).fill(integer2),
      ]);

      assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      const arg = Type.atom("abc");

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.flatten/1", [
        arg,
      ]);

      assertBoxedError(
        () => flatten(arg),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the argument is an improper list", () => {
      const arg = Type.improperList([
        Type.integer(1),
        Type.list([Type.integer(2), Type.integer(3)]),
        Type.integer(4),
        Type.integer(5),
      ]);

      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.do_flatten/2",
        [Type.integer(5), Type.list()],
      );

      assertBoxedError(
        () => flatten(arg),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the argument contains a nested improper list", () => {
      const nestedImproperList = Type.improperList([
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
      ]);

      const arg = Type.list([
        Type.integer(1),
        nestedImproperList,
        Type.integer(5),
      ]);

      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.do_flatten/2",
        [Type.integer(4), Type.list([Type.integer(5)])],
      );

      assertBoxedError(
        () => flatten(arg),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if a deeply nested list is improper at the bottom", () => {
      const arg = deepCharDataFixture({
        leaf: Type.improperList([integer3, integer4]),
      });

      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.do_flatten/2",
        [integer4, Type.list(Array(DEEP_NESTING).fill(integer2))],
      );

      assertBoxedError(
        () => flatten(arg),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        flatten(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "flatten", Type.list([atomAbc])),
      ]);
    });

    it("error frame carries the continuation in args", () => {
      let caught;

      try {
        flatten(
          Type.list([
            Type.improperList([integer2, integer3, integer4]),
            integer5,
          ]),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "do_flatten",
          Type.list([integer4, Type.list([integer5])]),
        ),
      ]);
    });
  });

  describe("flatten/2", () => {
    const flatten = Erlang_Lists["flatten/2"];

    it("empty list and empty tail", () => {
      const result = flatten(emptyList, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("empty list and non-empty tail", () => {
      const tail = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = flatten(emptyList, tail);

      assert.deepStrictEqual(result, tail);
    });

    it("non-nested list and empty tail", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = flatten(list, emptyList);

      assert.deepStrictEqual(result, list);
    });

    it("non-nested list and non-empty tail", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const tail = Type.list([
        Type.integer(4),
        Type.integer(5),
        Type.integer(6),
      ]);

      const result = flatten(list, tail);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
        Type.integer(5),
        Type.integer(6),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("nested list and non-empty tail", () => {
      const list = Type.list([
        Type.integer(1),
        Type.list([
          Type.integer(2),
          Type.list([Type.integer(3), Type.integer(4)]),
        ]),
      ]);

      const tail = Type.list([Type.integer(5), Type.integer(6)]);

      const result = flatten(list, tail);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
        Type.integer(5),
        Type.integer(6),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("deeply nested empty lists", () => {
      const list = Type.list([emptyList, Type.list([emptyList])]);
      const tail = Type.list([Type.integer(1), Type.integer(2)]);

      const result = flatten(list, tail);
      const expected = Type.list([Type.integer(1), Type.integer(2)]);

      assert.deepStrictEqual(result, expected);
    });

    it("deeply nested list and non-empty tail", () => {
      const result = flatten(
        deepCharDataFixture({leaf: integer3}),
        Type.list([integer4, integer5]),
      );

      const expected = Type.list([
        ...Array(DEEP_NESTING).fill(integer1),
        integer3,
        ...Array(DEEP_NESTING).fill(integer2),
        integer4,
        integer5,
      ]);

      assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
    });

    it("improper tail", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);

      const tail = Type.improperList([
        Type.integer(3),
        Type.integer(4),
        Type.integer(5),
      ]);

      const result = flatten(list, tail);

      const expected = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
        Type.integer(5),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not a list", () => {
      const list = Type.atom("abc");
      const tail = Type.list([Type.integer(1), Type.integer(2)]);

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.flatten/2", [
        list,
        tail,
      ]);

      assertBoxedError(
        () => flatten(list, tail),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an improper list", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const tail = Type.list([Type.integer(4), Type.integer(5)]);

      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.do_flatten/2",
        [Type.integer(3), tail],
      );

      assertBoxedError(
        () => flatten(list, tail),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument contains a nested improper list", () => {
      const nestedImproperList = Type.improperList([
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
      ]);

      const list = Type.list([Type.integer(1), nestedImproperList]);
      const tail = Type.list([Type.integer(5), Type.integer(6)]);

      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.do_flatten/2",
        [Type.integer(4), tail],
      );

      assertBoxedError(
        () => flatten(list, tail),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", () => {
      const list = Type.list([Type.integer(1), Type.integer(2)]);
      const tail = Type.atom("abc");

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.flatten/2", [
        list,
        tail,
      ]);

      assertBoxedError(
        () => flatten(list, tail),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("error frame carries the continuation in args", () => {
      let caught;

      try {
        flatten(Type.improperList([integer1, integer2]), Type.list([integer3]));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "do_flatten",
          Type.list([integer2, Type.list([integer3])]),
        ),
      ]);
    });
  });

  describe("foldl/3", () => {
    const foldl = Erlang_Lists["foldl/3"];

    const fun = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.variablePattern("elem"),
            Type.variablePattern("acc"),
          ],
          guards: [],
          body: (context) => {
            return Type.list([
              context.vars.elem,
              ...Type.listToArray(context.vars.acc),
            ]);
          },
        },
      ],
      contextFixture(),
    );

    const acc = Type.list();

    it("reduces empty list", () => {
      const result = foldl(fun, acc, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("reduces non-empty list", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = foldl(fun, acc, list);

      const expected = Type.list([
        Type.integer(3),
        Type.integer(2),
        Type.integer(1),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foldl/3", [
        Type.atom("abc"),
        acc,
        emptyList,
      ]);

      assertBoxedError(
        () => foldl(Type.atom("abc"), acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 2", () => {
      const fun = Type.anonymousFunction(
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
        contextFixture(),
      );

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foldl/3", [
        fun,
        acc,
        emptyList,
      ]);

      assertBoxedError(
        () => foldl(fun, acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises CaseClauseError if the third argument is not a list", () => {
      assertBoxedError(
        () => foldl(fun, acc, Type.atom("abc")),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("abc")),
      );
    });

    it("raises FunctionClauseError if the third argument is an improper list", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assertBoxedError(
        () => foldl(fun, acc, list),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldl_1/3", [
          fun,
          Type.list([Type.integer(2), Type.integer(1)]),
          Type.integer(3),
        ]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        foldl(atomAbc, acc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foldl", Type.list([atomAbc, acc, emptyList])),
      ]);
    });

    it("error frame carries the folded accumulator and the improper tail in args", () => {
      let caught;

      try {
        foldl(fun, acc, Type.improperList([integer1, integer2, integer3]));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "foldl_1",
          Type.list([fun, Type.list([integer2, integer1]), integer3]),
        ),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem", "acc"], (_context) =>
        Type.integer(0),
      );

      assertCallbackCantWaitError(() =>
        Erlang_Lists["foldl/3"](
          fun,
          Type.integer(0),
          Type.list([Type.integer(1)]),
        ),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("foldl@async/3", () => {
    const foldl = Erlang_Lists["foldl@async/3"];

    const prependBody = (context) =>
      Type.list([context.vars.elem, ...Type.listToArray(context.vars.acc)]);

    const fun = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.variablePattern("elem"),
            Type.variablePattern("acc"),
          ],
          guards: [],
          body: prependBody,
        },
      ],
      contextFixture(),
    );

    // Resolves each callback later the earlier its element is in the list, so
    // a fold that doesn't wait for each callback before the next one would
    // get the order wrong.
    const asyncFun = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.variablePattern("elem"),
            Type.variablePattern("acc"),
          ],
          guards: [],
          body: async (context) => {
            const delay = 4 - Type.integerToNumber(context.vars.elem);
            await new Promise((resolve) => setTimeout(resolve, delay));

            return prependBody(context);
          },
        },
      ],
      contextFixture(),
    );

    const acc = Type.list();

    it("reduces empty list", async () => {
      const result = await foldl(asyncFun, acc, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("reduces non-empty list with a callback that returns a value", async () => {
      const result = await foldl(fun, acc, Type.list([integer1, integer2]));

      assert.deepStrictEqual(result, Type.list([integer2, integer1]));
    });

    it("waits for each callback that returns a promise, in order", async () => {
      const list = Type.list([integer1, integer2, integer3]);

      const result = await foldl(asyncFun, acc, list);

      assert.deepStrictEqual(result, Type.list([integer3, integer2, integer1]));
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foldl/3", [
        atomAbc,
        acc,
        emptyList,
      ]);

      await assertBoxedErrorAsync(
        () => foldl(atomAbc, acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 2", async () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) => context.vars.x,
          },
        ],
        contextFixture(),
      );

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foldl/3", [
        fun,
        acc,
        emptyList,
      ]);

      await assertBoxedErrorAsync(
        () => foldl(fun, acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises CaseClauseError if the third argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => foldl(asyncFun, acc, atomAbc),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomAbc),
      );
    });

    it("raises FunctionClauseError with the folded accumulator if the third argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => foldl(asyncFun, acc, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldl_1/3", [
          asyncFun,
          Type.list([integer2, integer1]),
          integer3,
        ]),
      );
    });

    it("error frame carries args", async () => {
      let caught;

      try {
        await foldl(atomAbc, acc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foldl", Type.list([atomAbc, acc, emptyList])),
      ]);
    });

    it("error frame carries the folded accumulator and the improper tail in args", async () => {
      let caught;

      try {
        await foldl(asyncFun, acc, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "foldl_1",
          Type.list([asyncFun, Type.list([integer2, integer1]), integer3]),
        ),
      ]);
    });
  });

  describe("foldr/3", () => {
    const foldr = Erlang_Lists["foldr/3"];

    const fun = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.variablePattern("elem"),
            Type.variablePattern("acc"),
          ],
          guards: [],
          body: (context) => {
            return Type.list([
              context.vars.elem,
              ...Type.listToArray(context.vars.acc),
            ]);
          },
        },
      ],
      contextFixture(),
    );

    const acc = Type.list();

    it("reduces empty list", () => {
      const result = foldr(fun, acc, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("reduces non-empty list", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = foldr(fun, acc, list);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foldr/3", [
        Type.atom("abc"),
        acc,
        emptyList,
      ]);

      assertBoxedError(
        () => foldr(Type.atom("abc"), acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 2", () => {
      const fun = Type.anonymousFunction(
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
        contextFixture(),
      );

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foldr/3", [
        fun,
        acc,
        emptyList,
      ]);

      assertBoxedError(
        () => foldr(fun, acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the third argument is not a list", () => {
      assertBoxedError(
        () => foldr(fun, acc, Type.atom("abc")),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldr_1/3", [
          fun,
          acc,
          Type.atom("abc"),
        ]),
      );
    });

    it("raises FunctionClauseError if the third argument is an improper list", () => {
      const improperList = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assertBoxedError(
        () => foldr(fun, acc, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldr_1/3", [
          fun,
          acc,
          Type.integer(3),
        ]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        foldr(atomAbc, acc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foldr", Type.list([atomAbc, acc, emptyList])),
      ]);
    });

    it("error frame carries the improper tail in args", () => {
      let caught;

      try {
        foldr(fun, acc, Type.improperList([integer1, integer2, integer3]));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foldr_1", Type.list([fun, acc, integer3])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem", "acc"], (_context) =>
        Type.integer(0),
      );

      assertCallbackCantWaitError(() =>
        Erlang_Lists["foldr/3"](
          fun,
          Type.integer(0),
          Type.list([Type.integer(1)]),
        ),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("foldr@async/3", () => {
    const foldr = Erlang_Lists["foldr@async/3"];
    const calls = [];
    const acc = Type.list();

    const prepend = (context) =>
      Type.list([context.vars.elem, ...Type.listToArray(context.vars.acc)]);

    const fun = syncFunFixture(["elem", "acc"], prepend);
    const asyncFun = asyncFunFixture(["elem", "acc"], prepend, calls);

    beforeEach(() => {
      calls.length = 0;
    });

    it("reduces empty list", async () => {
      assert.deepStrictEqual(await foldr(asyncFun, acc, emptyList), acc);
    });

    it("reduces non-empty list with a callback that returns a value", async () => {
      assert.deepStrictEqual(await foldr(fun, acc, list2), list2);
    });

    it("waits for each callback that returns a promise, from the last element", async () => {
      assert.deepStrictEqual(
        await foldr(asyncFun, acc, properList),
        properList,
      );

      assert.deepStrictEqual(
        calls,
        callsInOrder([integer3, integer2, integer1]),
      );
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      await assertBoxedErrorAsync(
        () => foldr(atomAbc, acc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldr/3", [
          atomAbc,
          acc,
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 2", async () => {
      await assertBoxedErrorAsync(
        () => foldr(funArity1, acc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldr/3", [
          funArity1,
          acc,
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the third argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => foldr(asyncFun, acc, atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldr_1/3", [
          asyncFun,
          acc,
          atomAbc,
        ]),
      );
    });

    it("raises FunctionClauseError without calling the callback if the third argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => foldr(asyncFun, acc, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foldr_1/3", [
          asyncFun,
          acc,
          integer3,
        ]),
      );

      assert.deepStrictEqual(calls, []);
    });

    it("error frame carries args", async () => {
      const caught = await catchAsync(() => foldr(atomAbc, acc, properList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foldr", Type.list([atomAbc, acc, properList])),
      ]);
    });

    it("error frame carries the initial accumulator and the improper tail in args", async () => {
      const caught = await catchAsync(() => foldr(asyncFun, acc, improperList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foldr_1", Type.list([asyncFun, acc, integer3])),
      ]);
    });
  });

  describe("foreach/2", () => {
    const foreach = Erlang_Lists["foreach/2"];

    const fun = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("elem")],
          guards: [],
          body: (context) => {
            return Erlang["*/2"](context.vars.elem, Type.integer(2));
          },
        },
      ],
      contextFixture(),
    );

    it("returns :ok for an empty list", () => {
      const result = foreach(fun, emptyList);

      assert.deepStrictEqual(result, Type.atom("ok"));
    });

    it("returns :ok for a non-empty list", () => {
      const result = foreach(
        fun,
        Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));
    });

    it("calls the function for each element in order", () => {
      const collected = [];

      const collectFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              collected.push(context.vars.elem);
              return context.vars.elem;
            },
          },
        ],
        contextFixture(),
      );

      foreach(
        collectFun,
        Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assert.deepStrictEqual(collected, [
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foreach/2", [
        atomAbc,
        properList,
      ]);

      assertBoxedError(
        () => foreach(atomAbc, properList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.foreach/2", [
        funArity2,
        properList,
      ]);

      assertBoxedError(
        () => foreach(funArity2, properList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", () => {
      assertBoxedError(
        () => foreach(fun, atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foreach_1/2", [fun, atomAbc]),
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list", () => {
      assertBoxedError(
        () => foreach(fun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foreach_1/2", [fun, integer3]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        foreach(atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foreach", Type.list([atomAbc, emptyList])),
      ]);
    });

    it("error frame carries the improper tail in args", () => {
      let caught;

      try {
        foreach(fun, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foreach_1", Type.list([fun, integer3])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.atom("ok"));

      assertCallbackCantWaitError(() =>
        Erlang_Lists["foreach/2"](fun, Type.list([Type.integer(1)])),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("foreach@async/2", () => {
    const foreach = Erlang_Lists["foreach@async/2"];
    const calls = [];

    const fun = syncFunFixture(["x"], (context) => {
      calls.push(["sync", context.vars.x]);
      return atomAbc;
    });

    const asyncFun = asyncFunFixture(["x"], (_context) => atomAbc, calls);

    beforeEach(() => {
      calls.length = 0;
    });

    it("returns :ok for empty list", async () => {
      assert.deepStrictEqual(
        await foreach(asyncFun, emptyList),
        Type.atom("ok"),
      );
      assert.deepStrictEqual(calls, []);
    });

    it("calls a callback that returns a value for each element", async () => {
      assert.deepStrictEqual(await foreach(fun, list2), Type.atom("ok"));

      assert.deepStrictEqual(calls, [
        ["sync", integer1],
        ["sync", integer2],
      ]);
    });

    it("waits for each callback that returns a promise, in order", async () => {
      assert.deepStrictEqual(
        await foreach(asyncFun, properList),
        Type.atom("ok"),
      );

      assert.deepStrictEqual(
        calls,
        callsInOrder([integer1, integer2, integer3]),
      );
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      await assertBoxedErrorAsync(
        () => foreach(atomAbc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foreach/2", [atomAbc, properList]),
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", async () => {
      await assertBoxedErrorAsync(
        () => foreach(funArity2, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foreach/2", [
          funArity2,
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => foreach(asyncFun, atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foreach_1/2", [asyncFun, atomAbc]),
      );
    });

    it("raises FunctionClauseError after the proper part if the second argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => foreach(asyncFun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.foreach_1/2", [asyncFun, integer3]),
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1, integer2]));
    });

    it("error frame carries args", async () => {
      const caught = await catchAsync(() => foreach(atomAbc, properList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foreach", Type.list([atomAbc, properList])),
      ]);
    });

    it("error frame carries the improper tail in args", async () => {
      const caught = await catchAsync(() => foreach(asyncFun, improperList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "foreach_1", Type.list([asyncFun, integer3])),
      ]);
    });
  });

  describe("keydelete/3", () => {
    const keydelete = Erlang_Lists["keydelete/3"];

    it("returns the original list if tuples list is empty", () => {
      const result = keydelete(atomC, integer1, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("single tuple, no match", () => {
      const tuples = Type.list([Type.tuple([atomA, integer2, float3])]);
      const result = keydelete(atomC, integer1, tuples);

      assert.deepStrictEqual(result, tuples);
    });

    it("single tuple, match at first index", () => {
      const tuples = Type.list([Type.tuple([atomA, integer2, float3])]);
      const result = keydelete(atomA, integer1, tuples);

      assert.deepStrictEqual(result, emptyList);
    });

    it("single tuple, match at middle index", () => {
      const tuples = Type.list([Type.tuple([integer1, atomB, float3])]);
      const result = keydelete(atomB, integer2, tuples);

      assert.deepStrictEqual(result, emptyList);
    });

    it("single tuple, match at last index", () => {
      const tuples = Type.list([Type.tuple([integer1, float2, atomC])]);
      const result = keydelete(atomC, integer3, tuples);

      assert.deepStrictEqual(result, emptyList);
    });

    it("multiple tuples, no match", () => {
      const tuples = Type.list([
        Type.tuple([atomA, integer2, float3]),
        Type.tuple([atomD, atomE, atomF]),
        Type.tuple([atomG, atomH, atomI]),
      ]);

      const result = keydelete(atomC, integer1, tuples);

      assert.deepStrictEqual(result, tuples);
    });

    it("multiple tuples, match first tuple", () => {
      const tuple2 = Type.tuple([atomD, atomE, atomF]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        Type.tuple([atomA, integer2, float3]),
        tuple2,
        tuple3,
      ]);

      const result = keydelete(atomA, integer1, tuples);
      const expected = Type.list([tuple2, tuple3]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match middle tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        tuple1,
        Type.tuple([atomA, integer2, float3]),
        tuple3,
      ]);

      const result = keydelete(atomA, integer1, tuples);
      const expected = Type.list([tuple1, tuple3]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match last tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple2 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        tuple1,
        tuple2,
        Type.tuple([atomA, integer2, float3]),
      ]);

      const result = keydelete(atomA, integer1, tuples);
      const expected = Type.list([tuple1, tuple2]);

      assert.deepStrictEqual(result, expected);
    });

    it("applies non-strict comparison", () => {
      const tuples = Type.list([Type.tuple([float2])]);
      const result = keydelete(integer2, integer1, tuples);

      assert.deepStrictEqual(result, emptyList);
    });

    it("raises FunctionClauseError if the second argument (index) is not an integer", () => {
      assertBoxedError(
        () => keydelete(atomA, float2, Type.list()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keydelete/3", [
          atomA,
          float2,
          Type.list(),
        ]),
      );
    });

    it("raises FunctionClauseError if the second argument (index) is smaller than 1", () => {
      assertBoxedError(
        () => keydelete(atomA, integer0, Type.list()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keydelete/3", [
          atomA,
          integer0,
          Type.list(),
        ]),
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is not a list", () => {
      const tuples = Type.tuple([Type.tuple([atomB]), Type.tuple([atomC])]);

      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keydelete3/3", [
        atomA,
        integer1,
        tuples,
      ]);

      assertBoxedError(
        () => keydelete(atomA, integer1, tuples),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is an improper list", () => {
      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keydelete3/3", [
        atomA,
        integer1,
        Type.tuple([atomD]),
      ]);

      const tuples = Type.improperList([
        Type.tuple([atomB]),
        Type.tuple([atomC]),
        Type.tuple([atomD]),
      ]);

      assertBoxedError(
        () => keydelete(atomA, integer1, tuples),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        keydelete(atomA, atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keydelete",
          Type.list([atomA, atomAbc, emptyList]),
        ),
      ]);
    });

    it("error frame carries args for a non-list third argument", () => {
      let caught;

      try {
        keydelete(atomA, integer1, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keydelete3",
          Type.list([atomA, integer1, atomAbc]),
        ),
      ]);
    });
  });

  describe("keyfind/3", () => {
    const keyfind = Erlang_Lists["keyfind/3"];

    it("returns the tuple that contains the given value at the given one-based index", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      const tuples = Type.list([
        Type.tuple([Type.integer(1), Type.integer(2)]),
        Type.atom("abc"),
        tuple,
      ]);

      const result = keyfind(Type.integer(7), Type.integer(3), tuples);

      assert.deepStrictEqual(result, tuple);
    });

    it("returns false if there is no tuple that fulfills the given conditions", () => {
      const result = keyfind(
        Type.integer(7),
        Type.integer(3),
        Type.list([Type.atom("abc")]),
      );

      assertBoxedFalse(result);
    });

    it("raises ArgumentError if the second argument (index) is not an integer", () => {
      assertBoxedError(
        () => keyfind(Type.atom("abc"), Type.atom("xyz"), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument (index) is smaller than 1", () => {
      assertBoxedError(
        () => keyfind(Type.atom("abc"), Type.integer(0), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the third argument (tuples) is not a list", () => {
      assertBoxedError(
        () => keyfind(Type.atom("abc"), Type.integer(1), Type.atom("xyz")),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("raises ArgumentError if the third argument (tuples) is an improper list", () => {
      assertBoxedError(
        () =>
          keyfind(
            Type.integer(7),
            Type.integer(4),
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("returns a matching tuple that comes before an improper tail", () => {
      const tuple = Type.tuple([Type.integer(1)]);

      const result = keyfind(
        Type.integer(1),
        Type.integer(1),
        Type.improperList([tuple, Type.atom("t")]),
      );

      assert.deepStrictEqual(result, tuple);
    });

    it("returns the first matching tuple when more tuples come before an improper tail", () => {
      const tuple = Type.tuple([Type.integer(1)]);

      const result = keyfind(
        Type.integer(1),
        Type.integer(1),
        Type.improperList([
          tuple,
          Type.tuple([Type.integer(2)]),
          Type.atom("t"),
        ]),
      );

      assert.deepStrictEqual(result, tuple);
    });

    it("raises ArgumentError if no tuple before an improper tail matches", () => {
      assertBoxedError(
        () =>
          keyfind(
            Type.integer(2),
            Type.integer(1),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError if only the improper tail is a matching tuple", () => {
      assertBoxedError(
        () =>
          keyfind(
            Type.integer(1),
            Type.integer(1),
            Type.improperList([
              Type.tuple([Type.integer(2)]),
              Type.tuple([Type.integer(1)]),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("accepts the largest small integer index", () => {
      const result = keyfind(
        Type.integer(1),
        Type.integer(2n ** 59n - 1n),
        Type.list(),
      );

      assertBoxedFalse(result);
    });

    it("raises ArgumentError if the second argument (index) is not a small integer", () => {
      assertBoxedError(
        () => keyfind(Type.integer(1), Type.integer(2n ** 59n), Type.list()),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError for both an out of range index and an improper list", () => {
      assertBoxedError(
        () =>
          keyfind(
            Type.integer(1),
            Type.integer(0),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [2, "out of range"],
          [3, "not a proper list"],
        ]),
      );
    });

    it("raises ArgumentError only for the improper list if the index is not a small integer", () => {
      assertBoxedError(
        () =>
          keyfind(
            Type.integer(1),
            Type.integer(2n ** 59n),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        keyfind(atomAbc, Type.atom("xyz"), emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keyfind",
          Type.list([atomAbc, Type.atom("xyz"), emptyList]),
          stdlibErrorInfo(),
        ),
      ]);
    });
  });

  describe("keymember/3", () => {
    const keymember = Erlang_Lists["keymember/3"];

    it("returns true if there is a tuple that fulfills the given conditions", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      const tuples = Type.list([
        Type.tuple([Type.integer(1), Type.integer(2)]),
        Type.atom("abc"),
        tuple,
      ]);

      const result = keymember(Type.integer(7), Type.integer(3), tuples);

      assertBoxedTrue(result);
    });

    it("returns false if there is no tuple that fulfills the given conditions", () => {
      const result = keymember(
        Type.integer(7),
        Type.integer(3),
        Type.list([Type.atom("abc")]),
      );

      assertBoxedFalse(result);
    });

    it("raises ArgumentError if the second argument (index) is not an integer", () => {
      assertBoxedError(
        () => keymember(Type.atom("abc"), Type.atom("xyz"), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument (index) is smaller than 1", () => {
      assertBoxedError(
        () => keymember(Type.atom("abc"), Type.integer(0), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the third argument (tuples) is not a list", () => {
      assertBoxedError(
        () => keymember(Type.atom("abc"), Type.integer(1), Type.atom("xyz")),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("raises ArgumentError if the third argument (tuples) is an improper list", () => {
      assertBoxedError(
        () =>
          keymember(
            Type.integer(7),
            Type.integer(4),
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("returns true if a matching tuple comes before an improper tail", () => {
      const tuple = Type.tuple([Type.integer(1)]);

      const result = keymember(
        Type.integer(1),
        Type.integer(1),
        Type.improperList([tuple, Type.atom("t")]),
      );

      assertBoxedTrue(result);
    });

    it("returns true if more tuples follow a match before an improper tail", () => {
      const tuple = Type.tuple([Type.integer(1)]);

      const result = keymember(
        Type.integer(1),
        Type.integer(1),
        Type.improperList([
          tuple,
          Type.tuple([Type.integer(2)]),
          Type.atom("t"),
        ]),
      );

      assertBoxedTrue(result);
    });

    it("raises ArgumentError if no tuple before an improper tail matches", () => {
      assertBoxedError(
        () =>
          keymember(
            Type.integer(2),
            Type.integer(1),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError if only the improper tail is a matching tuple", () => {
      assertBoxedError(
        () =>
          keymember(
            Type.integer(1),
            Type.integer(1),
            Type.improperList([
              Type.tuple([Type.integer(2)]),
              Type.tuple([Type.integer(1)]),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("accepts the largest small integer index", () => {
      const result = keymember(
        Type.integer(1),
        Type.integer(2n ** 59n - 1n),
        Type.list(),
      );

      assertBoxedFalse(result);
    });

    it("raises ArgumentError if the second argument (index) is not a small integer", () => {
      assertBoxedError(
        () => keymember(Type.integer(1), Type.integer(2n ** 59n), Type.list()),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError for both an out of range index and an improper list", () => {
      assertBoxedError(
        () =>
          keymember(
            Type.integer(1),
            Type.integer(0),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [2, "out of range"],
          [3, "not a proper list"],
        ]),
      );
    });

    it("raises ArgumentError only for the improper list if the index is not a small integer", () => {
      assertBoxedError(
        () =>
          keymember(
            Type.integer(1),
            Type.integer(2n ** 59n),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        keymember(atomAbc, Type.atom("xyz"), emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keymember",
          Type.list([atomAbc, Type.atom("xyz"), emptyList]),
          stdlibErrorInfo(),
        ),
      ]);
    });
  });

  describe("keyreplace/4", () => {
    const keyreplace = Erlang_Lists["keyreplace/4"];

    it("returns the original list if tuples list is empty", () => {
      const result = keyreplace(atomC, integer1, emptyList, tupleX);

      assert.deepStrictEqual(result, emptyList);
    });

    it("single tuple, no match", () => {
      const tuples = Type.list([Type.tuple([atomA, integer2, float3])]);
      const result = keyreplace(atomC, integer1, tuples, tupleX);

      assert.deepStrictEqual(result, tuples);
    });

    it("single tuple, match at first index", () => {
      const tuples = Type.list([Type.tuple([atomA, integer2, float3])]);
      const result = keyreplace(atomA, integer1, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("single tuple, match at middle index", () => {
      const tuples = Type.list([Type.tuple([integer1, atomB, float3])]);
      const result = keyreplace(atomB, integer2, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("single tuple, match at last index", () => {
      const tuples = Type.list([Type.tuple([integer1, float2, atomC])]);
      const result = keyreplace(atomC, integer3, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("multiple tuples, no match", () => {
      const tuples = Type.list([
        Type.tuple([atomA, integer2, float3]),
        Type.tuple([atomD, atomE, atomF]),
        Type.tuple([atomG, atomH, atomI]),
      ]);

      const result = keyreplace(atomC, integer1, tuples, tupleX);

      assert.deepStrictEqual(result, tuples);
    });

    it("multiple tuples, match first tuple", () => {
      const tuple2 = Type.tuple([atomD, atomE, atomF]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        Type.tuple([atomA, integer2, float3]),
        tuple2,
        tuple3,
      ]);

      const result = keyreplace(atomA, integer1, tuples, tupleX);
      const expected = Type.list([tupleX, tuple2, tuple3]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match middle tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        tuple1,
        Type.tuple([atomA, integer2, float3]),
        tuple3,
      ]);

      const result = keyreplace(atomA, integer1, tuples, tupleX);
      const expected = Type.list([tuple1, tupleX, tuple3]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match last tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple2 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        tuple1,
        tuple2,
        Type.tuple([atomA, integer2, float3]),
      ]);

      const result = keyreplace(atomA, integer1, tuples, tupleX);
      const expected = Type.list([tuple1, tuple2, tupleX]);

      assert.deepStrictEqual(result, expected);
    });

    it("applies non-strict comparison", () => {
      const tuples = Type.list([Type.tuple([float2])]);
      const result = keyreplace(integer2, integer1, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("raises FunctionClauseError if the second argument (index) is not an integer", () => {
      assertBoxedError(
        () => keyreplace(atomA, float2, Type.list(), Type.tuple()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keyreplace/4", [
          atomA,
          float2,
          Type.list(),
          Type.tuple(),
        ]),
      );
    });

    it("raises FunctionClauseError if the second argument (index) is smaller than 1", () => {
      assertBoxedError(
        () => keyreplace(atomA, integer0, Type.list(), Type.tuple()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keyreplace/4", [
          atomA,
          integer0,
          Type.list(),
          Type.tuple(),
        ]),
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is not a list", () => {
      const tuples = Type.tuple([Type.tuple([atomB]), Type.tuple([atomC])]);

      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keyreplace3/4", [
        atomA,
        integer1,
        tuples,
        Type.tuple(),
      ]);

      assertBoxedError(
        () => keyreplace(atomA, integer1, tuples, Type.tuple()),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is an improper list", () => {
      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keyreplace3/4", [
        atomA,
        integer1,
        Type.tuple([atomD]),
        Type.tuple(),
      ]);

      const tuples = Type.improperList([
        Type.tuple([atomB]),
        Type.tuple([atomC]),
        Type.tuple([atomD]),
      ]);

      assertBoxedError(
        () => keyreplace(atomA, integer1, tuples, Type.tuple()),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        keyreplace(atomA, atomAbc, emptyList, Type.tuple());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keyreplace",
          Type.list([atomA, atomAbc, emptyList, Type.tuple()]),
        ),
      ]);
    });

    it("error frame carries args for a non-list third argument", () => {
      let caught;

      try {
        keyreplace(atomA, integer1, atomAbc, Type.tuple());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keyreplace3",
          Type.list([atomA, integer1, atomAbc, Type.tuple()]),
        ),
      ]);
    });

    it("raises FunctionClauseError if the fourth argument (newTuple) is not a tuple", () => {
      assertBoxedError(
        () => keyreplace(atomA, integer1, Type.list(), atomX),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keyreplace/4", [
          atomA,
          integer1,
          Type.list(),
          atomX,
        ]),
      );
    });
  });

  describe("keysearch/3", () => {
    const keysearch = Erlang_Lists["keysearch/3"];

    it("returns a value tuple wrapping the first tuple that fulfills the given conditions", () => {
      const tuple = Type.tuple([Type.integer(1), Type.integer(2)]);

      const result = keysearch(
        Type.integer(1),
        Type.integer(1),
        Type.list([
          Type.atom("a"),
          Type.tuple([Type.integer(2)]),
          tuple,
          Type.tuple([Type.integer(1), Type.integer(3)]),
        ]),
      );

      assert.deepStrictEqual(result, Type.tuple([Type.atom("value"), tuple]));
    });

    it("matches the key at the given index", () => {
      const tuple = Type.tuple([Type.integer(0), Type.integer(1)]);

      const result = keysearch(
        Type.integer(1),
        Type.integer(2),
        Type.list([Type.tuple([Type.integer(1)]), tuple]),
      );

      assert.deepStrictEqual(result, Type.tuple([Type.atom("value"), tuple]));
    });

    it("compares keys with ==", () => {
      const tuple = Type.tuple([Type.integer(1)]);

      const result = keysearch(
        Type.float(1.0),
        Type.integer(1),
        Type.list([tuple]),
      );

      assert.deepStrictEqual(result, Type.tuple([Type.atom("value"), tuple]));
    });

    it("returns false if there is no tuple that fulfills the given conditions", () => {
      const result = keysearch(
        Type.integer(7),
        Type.integer(3),
        Type.list([Type.atom("abc"), Type.tuple([Type.integer(7)])]),
      );

      assertBoxedFalse(result);
    });

    it("returns a value tuple if a matching tuple comes before an improper tail", () => {
      const tuple = Type.tuple([Type.integer(1)]);

      const result = keysearch(
        Type.integer(1),
        Type.integer(1),
        Type.improperList([tuple, Type.atom("t")]),
      );

      assert.deepStrictEqual(result, Type.tuple([Type.atom("value"), tuple]));
    });

    it("raises ArgumentError if no tuple before an improper tail matches", () => {
      assertBoxedError(
        () =>
          keysearch(
            Type.integer(2),
            Type.integer(1),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError if the second argument (index) is not an integer", () => {
      assertBoxedError(
        () => keysearch(Type.integer(1), Type.atom("a"), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument (index) is a float", () => {
      assertBoxedError(
        () => keysearch(Type.integer(1), Type.float(1.0), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument (index) is 0", () => {
      assertBoxedError(
        () => keysearch(Type.integer(1), Type.integer(0), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the second argument (index) is negative", () => {
      assertBoxedError(
        () => keysearch(Type.integer(1), Type.integer(-1), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the second argument (index) is not a small integer", () => {
      assertBoxedError(
        () => keysearch(Type.integer(1), Type.integer(2n ** 59n), Type.list()),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError for both an out of range index and an improper list", () => {
      assertBoxedError(
        () =>
          keysearch(
            Type.integer(1),
            Type.integer(0),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [2, "out of range"],
          [3, "not a proper list"],
        ]),
      );
    });

    it("raises ArgumentError only for the improper list if the index is not a small integer", () => {
      assertBoxedError(
        () =>
          keysearch(
            Type.integer(1),
            Type.integer(2n ** 59n),
            Type.improperList([Type.tuple([Type.integer(1)]), Type.atom("t")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError if the third argument (tuples) is not a list", () => {
      assertBoxedError(
        () => keysearch(Type.integer(1), Type.integer(1), Type.atom("x")),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        keysearch(atomAbc, Type.atom("xyz"), emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keysearch",
          Type.list([atomAbc, Type.atom("xyz"), emptyList]),
          stdlibErrorInfo(),
        ),
      ]);
    });
  });

  describe("keysort/2", () => {
    const keysort = Erlang_Lists["keysort/2"];

    it("returns the empty list if the input is the empty list", () => {
      const result = keysort(Type.integer(3), emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("returns the unchanged one-element list", () => {
      const input = Type.list([Type.tuple([Type.atom("a"), Type.integer(2)])]);
      const result = keysort(Type.integer(1), input);

      assert.deepStrictEqual(result, input);
    });

    it("returns the unchanged one-element list even if the index is out of range of the tuple", () => {
      const input = Type.list([Type.tuple([Type.atom("a")])]);
      const result = keysort(Type.integer(3), input);

      assert.deepStrictEqual(result, input);
    });

    it("returns the unchanged one-element list even if the element is not a tuple", () => {
      const input = Type.list([Type.atom("a")]);
      const result = keysort(Type.integer(3), input);

      assert.deepStrictEqual(result, input);
    });

    it("sorts the list by the first element of each tuple", () => {
      const tuple1 = Type.tuple([Type.atom("b"), Type.integer(1)]);
      const tuple2 = Type.tuple([Type.atom("a"), Type.integer(2)]);
      const result = keysort(Type.integer(1), Type.list([tuple1, tuple2]));
      const expected = Type.list([tuple2, tuple1]);

      assert.deepStrictEqual(result, expected);
    });

    it("sorts the list by the middle element of each tuple", () => {
      const tuple1 = Type.tuple([
        Type.atom("a"),
        Type.integer(2),
        Type.atom("c"),
      ]);

      const tuple2 = Type.tuple([
        Type.atom("b"),
        Type.integer(1),
        Type.atom("d"),
      ]);

      const result = keysort(Type.integer(2), Type.list([tuple1, tuple2]));
      const expected = Type.list([tuple2, tuple1]);

      assert.deepStrictEqual(result, expected);
    });

    it("sorts the list by the last element of each tuple", () => {
      const tuple1 = Type.tuple([Type.atom("a"), Type.integer(2)]);
      const tuple2 = Type.tuple([Type.atom("b"), Type.integer(1)]);
      const result = keysort(Type.integer(2), Type.list([tuple1, tuple2]));
      const expected = Type.list([tuple2, tuple1]);

      assert.deepStrictEqual(result, expected);
    });

    it("is stable (preserves order of elements)", () => {
      const tuple1 = Type.tuple([Type.integer(1), Type.atom("a")]);
      const tuple2 = Type.tuple([Type.integer(1), Type.atom("b")]);
      const tuple3 = Type.tuple([Type.integer(1), Type.atom("c")]);
      const tuple4 = Type.tuple([Type.integer(1), Type.atom("d")]);
      const tuple5 = Type.tuple([Type.integer(2), Type.atom("e")]);
      const tuple6 = Type.tuple([Type.integer(3), Type.atom("f")]);
      const tuple7 = Type.tuple([Type.integer(3), Type.atom("g")]);
      const tuple8 = Type.tuple([Type.integer(4), Type.atom("h")]);

      const tuples = Type.list([
        tuple8,
        tuple1,
        tuple2,
        tuple6,
        tuple7,
        tuple3,
        tuple4,
        tuple5,
      ]);

      const result = keysort(Type.integer(1), tuples);

      const expected = Type.list([
        tuple1,
        tuple2,
        tuple3,
        tuple4,
        tuple5,
        tuple6,
        tuple7,
        tuple8,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not an integer", () => {
      assertBoxedError(
        () => keysort(Type.float(1.0), emptyList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keysort/2", [
          Type.float(1.0),
          emptyList,
        ]),
      );
    });

    it("raises FunctionClauseError if the first argument is zero integer", () => {
      assertBoxedError(
        () => keysort(Type.integer(0), emptyList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keysort/2", [
          Type.integer(0),
          emptyList,
        ]),
      );
    });

    it("raises FunctionClauseError if the first argument is a negative integer", () => {
      assertBoxedError(
        () => keysort(Type.integer(-1), emptyList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keysort/2", [
          Type.integer(-1),
          emptyList,
        ]),
      );
    });

    it("raises CaseClauseError if the second argument is not a list", () => {
      assertBoxedError(
        () => keysort(Type.integer(1), Type.atom("a")),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("a")),
      );
    });

    it("raises CaseClauseError if the second argument is a two-element improper list", () => {
      assertBoxedError(
        () =>
          keysort(
            Type.integer(1),
            Type.improperList([Type.integer(1), Type.integer(2)]),
          ),
        "CaseClauseError",
        buildCaseClauseErrorMsg(
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ),
      );
    });

    // Client-side error message is intentionally simplified.
    it("raises FunctionClauseError if the second argument is a larger improper list of tuples", () => {
      const index = Type.integer(1);

      const input = Type.improperList([
        Type.tuple([Type.atom("a")]),
        Type.tuple([Type.atom("b")]),
        Type.tuple([Type.atom("c")]),
      ]);

      assertBoxedError(
        () => keysort(index, input),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keysplit_1/8"),
      );
    });

    it("raises ArgumentError if the second argument is a larger improper list of non tuples", () => {
      assertBoxedError(
        () => keysort(Type.integer(1), improperList),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a tuple"),
      );
    });

    it("raises ArgumentError if an element of the list is not a tuple", () => {
      const input = Type.list([Type.tuple([Type.atom("a")]), Type.atom("b")]);

      assertBoxedError(
        () => keysort(Type.integer(1), input),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a tuple"),
      );
    });

    it("raises ArgumentError if the index is out of range for any tuple in the list", () => {
      const input = Type.list([Type.tuple([Type.atom("a")]), Type.tuple()]);

      assertBoxedError(
        () => keysort(Type.integer(1), input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        keysort(atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "keysort", Type.list([atomAbc, emptyList])),
      ]);
    });

    it("error frame carries args and error_info for a non-tuple element", () => {
      let caught;

      try {
        keysort(
          integer1,
          Type.improperList([Type.tuple([atomA]), atomX, integer3]),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "erlang",
          "element",
          Type.list([integer1, atomX]),
          ertsErrorInfo(),
        ),
      ]);
    });
  });

  describe("keystore/4", () => {
    const keystore = Erlang_Lists["keystore/4"];

    it("appends the new tuple if tuples list is empty", () => {
      const result = keystore(atomC, integer1, emptyList, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("single tuple, no match", () => {
      const tuples = Type.list([Type.tuple([atomA, integer2, float3])]);
      const result = keystore(atomC, integer1, tuples, tupleX);

      const expected = Type.list([
        Type.tuple([atomA, integer2, float3]),
        tupleX,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("single tuple, match at first index", () => {
      const tuples = Type.list([Type.tuple([atomA, integer2, float3])]);
      const result = keystore(atomA, integer1, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("single tuple, match at middle index", () => {
      const tuples = Type.list([Type.tuple([integer1, atomB, float3])]);
      const result = keystore(atomB, integer2, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("single tuple, match at last index", () => {
      const tuples = Type.list([Type.tuple([integer1, float2, atomC])]);
      const result = keystore(atomC, integer3, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("multiple tuples, no match", () => {
      const tuples = Type.list([
        Type.tuple([atomA, integer2, float3]),
        Type.tuple([atomD, atomE, atomF]),
        Type.tuple([atomG, atomH, atomI]),
      ]);

      const result = keystore(atomC, integer1, tuples, tupleX);

      const expected = Type.list([
        Type.tuple([atomA, integer2, float3]),
        Type.tuple([atomD, atomE, atomF]),
        Type.tuple([atomG, atomH, atomI]),
        tupleX,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match first tuple", () => {
      const tuple2 = Type.tuple([atomD, atomE, atomF]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        Type.tuple([atomA, integer2, float3]),
        tuple2,
        tuple3,
      ]);

      const result = keystore(atomA, integer1, tuples, tupleX);
      const expected = Type.list([tupleX, tuple2, tuple3]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match middle tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        tuple1,
        Type.tuple([atomA, integer2, float3]),
        tuple3,
      ]);

      const result = keystore(atomA, integer1, tuples, tupleX);
      const expected = Type.list([tuple1, tupleX, tuple3]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match last tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple2 = Type.tuple([atomG, atomH, atomI]);

      const tuples = Type.list([
        tuple1,
        tuple2,
        Type.tuple([atomA, integer2, float3]),
      ]);

      const result = keystore(atomA, integer1, tuples, tupleX);
      const expected = Type.list([tuple1, tuple2, tupleX]);

      assert.deepStrictEqual(result, expected);
    });

    it("skips tuple when its size is smaller than the index", () => {
      const tuples = Type.list([
        Type.tuple([atomA]),
        Type.tuple([atomB, atomA, atomC]),
      ]);

      const result = keystore(atomA, integer2, tuples, tupleX);
      const expected = Type.list([Type.tuple([atomA]), tupleX]);

      assert.deepStrictEqual(result, expected);
    });

    it("replaces only the first matching tuple", () => {
      const tuples = Type.list([
        Type.tuple([atomA, integer1]),
        Type.tuple([atomA, integer2]),
      ]);

      const result = keystore(atomA, integer1, tuples, tupleX);
      const expected = Type.list([tupleX, Type.tuple([atomA, integer2])]);

      assert.deepStrictEqual(result, expected);
    });

    it("applies non-strict comparison", () => {
      const tuples = Type.list([Type.tuple([float2])]);
      const result = keystore(integer2, integer1, tuples, tupleX);

      assert.deepStrictEqual(result, Type.list([tupleX]));
    });

    it("raises FunctionClauseError if the second argument (index) is not an integer", () => {
      assertBoxedError(
        () => keystore(atomA, float2, Type.list(), Type.tuple()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keystore/4", [
          atomA,
          float2,
          Type.list(),
          Type.tuple(),
        ]),
      );
    });

    it("raises FunctionClauseError if the second argument (index) is smaller than 1", () => {
      assertBoxedError(
        () => keystore(atomA, integer0, Type.list(), Type.tuple()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keystore/4", [
          atomA,
          integer0,
          Type.list(),
          Type.tuple(),
        ]),
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is not a list", () => {
      const tuples = Type.tuple([Type.tuple([atomB]), Type.tuple([atomC])]);

      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keystore2/4", [
        atomA,
        integer1,
        tuples,
        Type.tuple(),
      ]);

      assertBoxedError(
        () => keystore(atomA, integer1, tuples, Type.tuple()),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is an improper list", () => {
      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keystore2/4", [
        atomA,
        integer1,
        Type.tuple([atomD]),
        Type.tuple(),
      ]);

      const tuples = Type.improperList([
        Type.tuple([atomB]),
        Type.tuple([atomC]),
        Type.tuple([atomD]),
      ]);

      assertBoxedError(
        () => keystore(atomA, integer1, tuples, Type.tuple()),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        keystore(atomA, atomAbc, emptyList, Type.tuple());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keystore",
          Type.list([atomA, atomAbc, emptyList, Type.tuple()]),
        ),
      ]);
    });

    it("error frame carries args for a non-list third argument", () => {
      let caught;

      try {
        keystore(atomA, integer1, atomAbc, Type.tuple());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keystore2",
          Type.list([atomA, integer1, atomAbc, Type.tuple()]),
        ),
      ]);
    });

    it("raises FunctionClauseError if the fourth argument (newTuple) is not a tuple", () => {
      assertBoxedError(
        () => keystore(atomA, integer1, Type.list(), atomX),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keystore/4", [
          atomA,
          integer1,
          Type.list(),
          atomX,
        ]),
      );
    });
  });

  describe("keytake/3", () => {
    const keytake = Erlang_Lists["keytake/3"];

    it("returns false if tuples list is empty", () => {
      const result = keytake(atomC, integer1, emptyList);

      assertBoxedFalse(result);
    });

    it("single tuple, no match", () => {
      const tuples = Type.list([Type.tuple([atomA, integer2, float3])]);
      const result = keytake(atomC, integer1, tuples);

      assertBoxedFalse(result);
    });

    it("single tuple, match at first index", () => {
      const tuple = Type.tuple([atomA, integer2, float3]);
      const tuples = Type.list([tuple]);

      const result = keytake(atomA, integer1, tuples);
      const expected = Type.tuple([Type.atom("value"), tuple, emptyList]);

      assert.deepStrictEqual(result, expected);
    });

    it("single tuple, match at middle index", () => {
      const tuple = Type.tuple([integer1, atomB, float3]);
      const tuples = Type.list([tuple]);

      const result = keytake(atomB, integer2, tuples);
      const expected = Type.tuple([Type.atom("value"), tuple, emptyList]);

      assert.deepStrictEqual(result, expected);
    });

    it("single tuple, match at last index", () => {
      const tuple = Type.tuple([integer1, float2, atomC]);
      const tuples = Type.list([tuple]);

      const result = keytake(atomC, integer3, tuples);
      const expected = Type.tuple([Type.atom("value"), tuple, emptyList]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, no match", () => {
      const tuples = Type.list([
        Type.tuple([atomA, integer2, float3]),
        Type.tuple([atomD, atomE, atomF]),
        Type.tuple([atomG, atomH, atomI]),
      ]);

      const result = keytake(atomC, integer1, tuples);

      assertBoxedFalse(result);
    });

    it("multiple tuples, match first tuple", () => {
      const tuple1 = Type.tuple([atomA, integer2, float3]);
      const tuple2 = Type.tuple([atomD, atomE, atomF]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);
      const tuples = Type.list([tuple1, tuple2, tuple3]);

      const result = keytake(atomA, integer1, tuples);

      const expected = Type.tuple([
        Type.atom("value"),
        tuple1,
        Type.list([tuple2, tuple3]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match middle tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple2 = Type.tuple([atomA, integer2, float3]);
      const tuple3 = Type.tuple([atomG, atomH, atomI]);
      const tuples = Type.list([tuple1, tuple2, tuple3]);

      const result = keytake(atomA, integer1, tuples);

      const expected = Type.tuple([
        Type.atom("value"),
        tuple2,
        Type.list([tuple1, tuple3]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("multiple tuples, match last tuple", () => {
      const tuple1 = Type.tuple([atomD, atomE, atomF]);
      const tuple2 = Type.tuple([atomG, atomH, atomI]);
      const tuple3 = Type.tuple([atomA, integer2, float3]);
      const tuples = Type.list([tuple1, tuple2, tuple3]);

      const result = keytake(atomA, integer1, tuples);

      const expected = Type.tuple([
        Type.atom("value"),
        tuple3,
        Type.list([tuple1, tuple2]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("skips tuple when its size is smaller than the index", () => {
      const tuple1 = Type.tuple([atomA]);
      const tuple2 = Type.tuple([atomB, atomA, atomC]);
      const tuples = Type.list([tuple1, tuple2]);

      const result = keytake(atomA, integer2, tuples);

      const expected = Type.tuple([
        Type.atom("value"),
        tuple2,
        Type.list([tuple1]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns only the first matching tuple", () => {
      const tuple1 = Type.tuple([atomA, integer1]);
      const tuple2 = Type.tuple([atomA, integer2]);
      const tuples = Type.list([tuple1, tuple2]);

      const result = keytake(atomA, integer1, tuples);

      const expected = Type.tuple([
        Type.atom("value"),
        tuple1,
        Type.list([tuple2]),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("applies non-strict comparison", () => {
      const tuple = Type.tuple([float2]);
      const tuples = Type.list([tuple]);

      const result = keytake(integer2, integer1, tuples);
      const expected = Type.tuple([Type.atom("value"), tuple, emptyList]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the second argument (index) is not an integer", () => {
      assertBoxedError(
        () => keytake(atomA, float2, Type.list()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keytake/3", [
          atomA,
          float2,
          Type.list(),
        ]),
      );
    });

    it("raises FunctionClauseError if the second argument (index) is smaller than 1", () => {
      assertBoxedError(
        () => keytake(atomA, integer0, Type.list()),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.keytake/3", [
          atomA,
          integer0,
          Type.list(),
        ]),
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is not a list", () => {
      const tuples = Type.tuple([Type.tuple([atomB]), Type.tuple([atomC])]);

      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keytake/4", [
        atomA,
        integer1,
        tuples,
        emptyList,
      ]);

      assertBoxedError(
        () => keytake(atomA, integer1, tuples),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("raises FunctionClauseError if the third argument (tuples) is an improper list", () => {
      const tuples = Type.improperList([
        Type.tuple([atomB]),
        Type.tuple([atomC]),
        Type.tuple([atomD]),
      ]);

      const expectedMsg = buildFunctionClauseErrorMsg(":lists.keytake/4", [
        atomA,
        integer1,
        Type.tuple([atomD]),
        Type.list([Type.tuple([atomC]), Type.tuple([atomB])]),
      ]);

      assertBoxedError(
        () => keytake(atomA, integer1, tuples),
        "FunctionClauseError",
        expectedMsg,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        keytake(atomA, atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "keytake", Type.list([atomA, atomAbc, emptyList])),
      ]);
    });

    it("error frame carries the visited tuples in args for an improper list", () => {
      let caught;

      try {
        keytake(
          atomA,
          integer1,
          Type.improperList([
            Type.tuple([atomB]),
            Type.tuple([atomC]),
            Type.tuple([atomD]),
          ]),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "keytake",
          Type.list([
            atomA,
            integer1,
            Type.tuple([atomD]),
            Type.list([Type.tuple([atomC]), Type.tuple([atomB])]),
          ]),
        ),
      ]);
    });
  });

  describe("map/2", () => {
    const fun = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("elem")],
          guards: [],
          body: (context) => {
            return Erlang["*/2"](context.vars.elem, Type.integer(10));
          },
        },
      ],
      contextFixture(),
    );

    const map = Erlang_Lists["map/2"];

    it("maps empty list", () => {
      const result = map(fun, emptyList);
      assert.deepStrictEqual(result, emptyList);
    });

    it("maps non-empty list", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);
      const result = map(fun, list);

      const expected = Type.list([
        Type.integer(10),
        Type.integer(20),
        Type.integer(30),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.map/2", [
        Type.atom("abc"),
        emptyList,
      ]);

      assertBoxedError(
        () => map(Type.atom("abc"), emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    // Client error message is intentionally different than server error message.
    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.map/2", [
        funArity2,
        emptyList,
      ]);

      assertBoxedError(
        () => map(funArity2, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises CaseClauseError if the second argument is not a list", () => {
      assertBoxedError(
        () => map(fun, Type.atom("abc")),
        "CaseClauseError",
        buildCaseClauseErrorMsg(Type.atom("abc")),
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list", () => {
      assertBoxedError(
        () =>
          map(
            fun,
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ]),
          ),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.map_1/2", [fun, Type.integer(3)]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        map(atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "map", Type.list([atomAbc, emptyList])),
      ]);
    });

    it("error frame carries the improper tail in args", () => {
      let caught;

      try {
        map(fun, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "map_1", Type.list([fun, integer3])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.integer(0));

      assertCallbackCantWaitError(() =>
        Erlang_Lists["map/2"](fun, Type.list([Type.integer(1)])),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("map@async/2", () => {
    const map = Erlang_Lists["map@async/2"];

    const fun = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("elem")],
          guards: [],
          body: (context) => Erlang["*/2"](context.vars.elem, Type.integer(10)),
        },
      ],
      contextFixture(),
    );

    const calls = [];

    // Resolves each callback later the earlier its element is in the list, so
    // a map that runs the callbacks at once would finish them out of order.
    const asyncFun = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("elem")],
          guards: [],
          body: async (context) => {
            calls.push(["start", context.vars.elem]);

            const delay = 4 - Type.integerToNumber(context.vars.elem);
            await new Promise((resolve) => setTimeout(resolve, delay));

            calls.push(["end", context.vars.elem]);

            return Erlang["*/2"](context.vars.elem, Type.integer(10));
          },
        },
      ],
      contextFixture(),
    );

    beforeEach(() => {
      calls.length = 0;
    });

    it("maps empty list", async () => {
      const result = await map(asyncFun, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("maps non-empty list with a callback that returns a value", async () => {
      const result = await map(fun, Type.list([integer1, integer2]));

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(10), Type.integer(20)]),
      );
    });

    it("waits for each callback that returns a promise before the next one", async () => {
      const list = Type.list([integer1, integer2, integer3]);

      const result = await map(asyncFun, list);

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(10), Type.integer(20), Type.integer(30)]),
      );

      assert.deepStrictEqual(calls, [
        ["start", integer1],
        ["end", integer1],
        ["start", integer2],
        ["end", integer2],
        ["start", integer3],
        ["end", integer3],
      ]);
    });

    it("runs the waiting body of a callback built in waiting code", async () => {
      const waitingFun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (_context) => Type.atom("plain"),
          },
        ],
        contextFixture(),
        null,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: async (context) =>
              Erlang["*/2"](context.vars.elem, Type.integer(10)),
          },
        ],
      );

      const result = await map(waitingFun, Type.list([integer1, integer2]));

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(10), Type.integer(20)]),
      );
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.map/2", [
        atomAbc,
        emptyList,
      ]);

      await assertBoxedErrorAsync(
        () => map(atomAbc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 1", async () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.map/2", [
        funArity2,
        emptyList,
      ]);

      await assertBoxedErrorAsync(
        () => map(funArity2, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises CaseClauseError if the second argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => map(asyncFun, atomAbc),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomAbc),
      );
    });

    it("raises FunctionClauseError after mapping the proper part if the second argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => map(asyncFun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.map_1/2", [asyncFun, integer3]),
      );

      assert.deepStrictEqual(calls, [
        ["start", integer1],
        ["end", integer1],
        ["start", integer2],
        ["end", integer2],
      ]);
    });

    it("error frame carries args", async () => {
      let caught;

      try {
        await map(atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "map", Type.list([atomAbc, emptyList])),
      ]);
    });

    it("error frame carries the improper tail in args", async () => {
      let caught;

      try {
        await map(asyncFun, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "map_1", Type.list([asyncFun, integer3])),
      ]);
    });
  });

  describe("mapfoldl/3", () => {
    const fun = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.variablePattern("elem"),
            Type.variablePattern("acc"),
          ],
          guards: [],
          body: (context) => {
            return Type.tuple([
              Erlang["*/2"](context.vars.elem, Type.integer(10)),
              Erlang["+/2"](context.vars.acc, context.vars.elem),
            ]);
          },
        },
      ],
      contextFixture(),
    );

    const mapfoldl = Erlang_Lists["mapfoldl/3"];
    const acc = integer0;

    it("mapfolds empty list", () => {
      const result = mapfoldl(fun, acc, emptyList);
      const expected = Type.tuple([emptyList, acc]);

      assert.deepStrictEqual(result, expected);
    });

    it("mapfolds non-empty list", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = mapfoldl(fun, acc, list);

      const expected = Type.tuple([
        Type.list([Type.integer(10), Type.integer(20), Type.integer(30)]),
        Type.integer(6),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.mapfoldl/3", [
        Type.atom("abc"),
        acc,
        emptyList,
      ]);

      assertBoxedError(
        () => mapfoldl(Type.atom("abc"), acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 2", () => {
      const funArity1 = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("elem")],
            guards: [],
            body: (context) => {
              return context.vars.elem;
            },
          },
        ],
        contextFixture(),
      );

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.mapfoldl/3", [
        funArity1,
        acc,
        emptyList,
      ]);

      assertBoxedError(
        () => mapfoldl(funArity1, acc, emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the third argument is not a list", () => {
      const invalidArg = Type.atom("abc");

      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.mapfoldl_1/3",
        [fun, acc, invalidArg],
      );

      assertBoxedError(
        () => mapfoldl(fun, acc, invalidArg),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the third argument is an improper list", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const expectedMessage = buildFunctionClauseErrorMsg(
        ":lists.mapfoldl_1/3",
        [fun, Type.integer(3), Type.integer(3)],
      );

      assertBoxedError(
        () => mapfoldl(fun, acc, list),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises MatchError if the anonymous function does not return a 2-element tuple", () => {
      const invalidFun = Type.anonymousFunction(
        2,
        [
          {
            params: (_context) => [
              Type.variablePattern("elem"),
              Type.variablePattern("acc"),
            ],
            guards: [],
            body: (context) => {
              return Erlang["+/2"](context.vars.elem, context.vars.acc);
            },
          },
        ],
        contextFixture(),
      );

      assertBoxedError(
        () => mapfoldl(invalidFun, acc, Type.list([integer1])),
        "MatchError",
        buildMatchErrorMsg(integer1),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        mapfoldl(atomAbc, acc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "mapfoldl", Type.list([atomAbc, acc, emptyList])),
      ]);
    });

    it("error frame carries the folded accumulator and the improper tail in args", () => {
      let caught;

      try {
        mapfoldl(fun, acc, Type.improperList([integer1, integer2, integer3]));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "mapfoldl_1", Type.list([fun, integer3, integer3])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem", "acc"], (_context) =>
        Type.tuple([Type.integer(0), Type.integer(0)]),
      );

      assertCallbackCantWaitError(() =>
        Erlang_Lists["mapfoldl/3"](
          fun,
          Type.integer(0),
          Type.list([Type.integer(1)]),
        ),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("mapfoldl@async/3", () => {
    const mapfoldl = Erlang_Lists["mapfoldl@async/3"];
    const calls = [];
    const acc = Type.integer(0);

    // Maps each element to its double and sums the elements.
    const doubleAndSum = (context) =>
      Type.tuple([
        Erlang["*/2"](context.vars.elem, Type.integer(2)),
        Erlang["+/2"](context.vars.elem, context.vars.acc),
      ]);

    const fun = syncFunFixture(["elem", "acc"], doubleAndSum);
    const asyncFun = asyncFunFixture(["elem", "acc"], doubleAndSum, calls);

    // An atom tail, so it can't be mistaken for the folded accumulator.
    const tail = Type.atom("tail");
    const atomTailList = Type.improperList([integer1, integer2, tail]);

    beforeEach(() => {
      calls.length = 0;
    });

    it("maps and folds empty list", async () => {
      assert.deepStrictEqual(
        await mapfoldl(asyncFun, acc, emptyList),
        Type.tuple([emptyList, acc]),
      );
    });

    it("maps and folds non-empty list with a callback that returns a value", async () => {
      assert.deepStrictEqual(
        await mapfoldl(fun, acc, list2),
        Type.tuple([Type.list([integer2, integer4]), integer3]),
      );
    });

    it("waits for each callback that returns a promise, in order", async () => {
      assert.deepStrictEqual(
        await mapfoldl(asyncFun, acc, properList),
        Type.tuple([
          Type.list([integer2, integer4, Type.integer(6)]),
          Type.integer(6),
        ]),
      );

      assert.deepStrictEqual(
        calls,
        callsInOrder([integer1, integer2, integer3]),
      );
    });

    it("raises FunctionClauseError if the first argument is not an anonymous function", async () => {
      await assertBoxedErrorAsync(
        () => mapfoldl(atomAbc, acc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.mapfoldl/3", [
          atomAbc,
          acc,
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the first argument is an anonymous function with arity different than 2", async () => {
      await assertBoxedErrorAsync(
        () => mapfoldl(funArity1, acc, properList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.mapfoldl/3", [
          funArity1,
          acc,
          properList,
        ]),
      );
    });

    it("raises FunctionClauseError if the third argument is not a list", async () => {
      await assertBoxedErrorAsync(
        () => mapfoldl(asyncFun, acc, atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.mapfoldl_1/3", [
          asyncFun,
          acc,
          atomAbc,
        ]),
      );
    });

    it("raises FunctionClauseError with the folded accumulator if the third argument is an improper list", async () => {
      await assertBoxedErrorAsync(
        () => mapfoldl(asyncFun, acc, atomTailList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.mapfoldl_1/3", [
          asyncFun,
          integer3,
          tail,
        ]),
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1, integer2]));
    });

    it("raises MatchError at the first callback that resolves to a non-pair", async () => {
      const badFun = asyncFunFixture(
        ["elem", "acc"],
        (_context) => atomAbc,
        calls,
      );

      await assertBoxedErrorAsync(
        () => mapfoldl(badFun, acc, properList),
        "MatchError",
        buildMatchErrorMsg(atomAbc),
      );

      assert.deepStrictEqual(calls, callsInOrder([integer1]));
    });

    it("error frame carries args", async () => {
      const caught = await catchAsync(() => mapfoldl(atomAbc, acc, properList));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "mapfoldl", Type.list([atomAbc, acc, properList])),
      ]);
    });

    it("error frame carries the folded accumulator and the improper tail in args", async () => {
      const caught = await catchAsync(() =>
        mapfoldl(asyncFun, acc, atomTailList),
      );

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "mapfoldl_1",
          Type.list([asyncFun, integer3, tail]),
        ),
      ]);
    });
  });

  describe("max/1", () => {
    const max = Erlang_Lists["max/1"];
    const shuffle = (array) => array.sort(() => Math.random() - 0.5);

    it("returns the element from a list of length 1", () => {
      const list = Type.list([integer3]);
      const result = max(list);

      assert.deepStrictEqual(result, integer3);
    });

    it("returns the larger element from a list of size 2 with second being largest", () => {
      const list = Type.list([integer1, integer3]);
      const result = max(list);

      assertBoxedStrictEqual(result, integer3);
    });

    it("returns the larger element from a list of size 2 with first being largest", () => {
      const list = Type.list([integer3, integer1]);
      const result = max(list);

      assertBoxedStrictEqual(result, integer3);
    });

    it("returns the element from a list of size 2 when both are the same", () => {
      const list = Type.list([integer3, integer3]);
      const result = max(list);

      assertBoxedStrictEqual(result, integer3);
    });

    it("applies structural comparison", () => {
      const data = [
        atomA,
        float2,
        integer3,
        Type.bitstring("d"),
        Type.pid("my_node", [0, 1, 2]),
        Type.tuple([integer0, integer1]),
      ];

      const list = Type.list(shuffle(data));
      const result = max(list);

      assertBoxedStrictEqual(result, Type.bitstring("d"));
    });

    it("returns the largest element from a large list with many duplicates", () => {
      const data = [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 5, 5].map(
        Type.integer,
      );

      const list = Type.list(shuffle(data));
      const result = max(list);

      assertBoxedStrictEqual(result, integer5);
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.max/1", [
        atomAbc,
      ]);

      assertBoxedError(
        () => max(atomAbc),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the argument is an improper list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.max/2", [
        integer3,
        integer2,
      ]);

      assertBoxedError(
        () => max(improperList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        max(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "max", Type.list([atomAbc])),
      ]);
    });

    it("error frame carries the running maximum and the improper tail in args", () => {
      let caught;

      try {
        max(improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "max", Type.list([integer3, integer2])),
      ]);
    });

    it("raises FunctionClauseError if the argument is an empty list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.max/1", [
        emptyList,
      ]);

      assertBoxedError(
        () => max(emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });
  });

  describe("member/2", () => {
    const member = Erlang_Lists["member/2"];

    it("is a member of a proper list", () => {
      const result = member(Type.integer(2), properList);
      assertBoxedTrue(result);
    });

    it("is a non-last member of an improper list", () => {
      const result = member(Type.integer(2), improperList);
      assertBoxedTrue(result);
    });

    it("is the last member of an improper list", () => {
      assertBoxedError(
        () => member(Type.integer(3), improperList),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a proper list"),
      );
    });

    it("is not a member of a proper list", () => {
      const result = member(Type.integer(4), properList);
      assertBoxedFalse(result);
    });

    it("is not a member of an improper list", () => {
      assertBoxedError(
        () => member(Type.integer(4), improperList),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a proper list"),
      );
    });

    it("uses strict equality", () => {
      const list = Type.list([
        Type.integer(1),
        Type.float(2.0),
        Type.integer(3),
      ]);
      const result = member(Type.integer(2), list);

      assertBoxedFalse(result);
    });

    it("raises ArgumentError if the second argument is not a list", () => {
      assertBoxedError(
        () => member(Type.integer(2), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        member(integer2, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "member",
          Type.list([integer2, atomAbc]),
          stdlibErrorInfo(),
        ),
      ]);
    });
  });

  describe("min/1", () => {
    const min = Erlang_Lists["min/1"];
    const shuffle = (array) => array.sort(() => Math.random() - 0.5);

    it("returns the element from a list of length 1", () => {
      const list = Type.list([integer3]);
      const result = min(list);

      assert.deepStrictEqual(result, integer3);
    });

    it("returns the smaller element from a list of size 2 with first being smallest", () => {
      const list = Type.list([integer1, integer3]);
      const result = min(list);

      assertBoxedStrictEqual(result, integer1);
    });

    it("returns the smaller element from a list of size 2 with second being smallest", () => {
      const list = Type.list([integer3, integer1]);
      const result = min(list);

      assertBoxedStrictEqual(result, integer1);
    });

    it("returns the element from a list of size 2 when both are the same", () => {
      const list = Type.list([integer3, integer3]);
      const result = min(list);

      assertBoxedStrictEqual(result, integer3);
    });

    it("applies structural comparison", () => {
      const data = [
        atomA,
        float2,
        integer3,
        Type.bitstring("d"),
        Type.pid("my_node", [0, 1, 2]),
        Type.tuple([integer0, integer1]),
      ];

      const list = Type.list(shuffle(data));
      const result = min(list);

      assertBoxedStrictEqual(result, float2);
    });

    it("returns the smallest element from a large list with many duplicates", () => {
      const data = [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 5, 5].map(
        Type.integer,
      );

      const list = Type.list(shuffle(data));
      const result = min(list);

      assertBoxedStrictEqual(result, integer1);
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.min/1", [
        atomAbc,
      ]);

      assertBoxedError(
        () => min(atomAbc),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the argument is an improper list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.min/2", [
        integer3,
        integer1,
      ]);

      assertBoxedError(
        () => min(improperList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        min(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "min", Type.list([atomAbc])),
      ]);
    });

    it("error frame carries the running minimum and the improper tail in args", () => {
      let caught;

      try {
        min(improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "min", Type.list([integer3, integer1])),
      ]);
    });

    it("raises FunctionClauseError if the argument is an empty list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.min/1", [
        emptyList,
      ]);

      assertBoxedError(
        () => min(emptyList),
        "FunctionClauseError",
        expectedMessage,
      );
    });
  });

  describe("prefix/2", () => {
    const prefix = Erlang_Lists["prefix/2"];

    it("returns true if the first one-element list is a prefix of the second list", () => {
      const result = prefix(list1, list2);

      assertBoxedTrue(result);
    });

    it("returns true if the first multiple-element list is a prefix of the second list", () => {
      const result = prefix(list2, list3);

      assertBoxedTrue(result);
    });

    it("returns true if the lists are the same", () => {
      const result = prefix(list2, list2);

      assertBoxedTrue(result);
    });

    it("returns true if both lists contain the same single element", () => {
      const result = prefix(list1, list1);

      assertBoxedTrue(result);
    });

    it("returns true if both lists are empty", () => {
      const result = prefix(Type.list(), Type.list());

      assertBoxedTrue(result);
    });

    it("returns true when the first list is empty", () => {
      const result = prefix(Type.list(), list2);

      assertBoxedTrue(result);
    });

    it("returns false if the first list is not a prefix of the second list", () => {
      const result = prefix(list2, list1);

      assertBoxedFalse(result);
    });

    it("returns false if the first list has an element that differs from the corresponding element in the second list", () => {
      const result = prefix(
        Type.list([Type.integer(1), Type.integer(3)]),
        list3,
      );

      assertBoxedFalse(result);
    });

    it("returns false if the first argument is an improper list that has no common prefix with the second proper list", () => {
      const result = prefix(
        Type.improperList([Type.integer(1), Type.integer(2)]),
        Type.list([Type.integer(3), Type.integer(4)]),
      );

      assertBoxedFalse(result);
    });

    it("returns false if the first argument is an improper list that shares a shorter prefix with the second proper list", () => {
      const result = prefix(
        Type.improperList([Type.integer(1), Type.integer(2), Type.integer(3)]),
        Type.list([Type.integer(1), Type.integer(4)]),
      );

      assertBoxedFalse(result);
    });

    it("returns false if the second argument is an improper list that has no common prefix with the first proper list", () => {
      const result = prefix(
        Type.list([Type.integer(1), Type.integer(2)]),
        Type.improperList([Type.integer(3), Type.integer(4)]),
      );

      assertBoxedFalse(result);
    });

    it("returns false if the second argument is an improper list that shares a shorter prefix with the first proper list", () => {
      const result = prefix(
        Type.list([Type.integer(1), Type.integer(4)]),
        Type.improperList([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assertBoxedFalse(result);
    });

    it("returns false if both lists are improper with no common prefix", () => {
      const result = prefix(
        Type.improperList([Type.integer(1), Type.integer(2)]),
        Type.improperList([Type.integer(3), Type.integer(4)]),
      );

      assertBoxedFalse(result);
    });

    it("returns false if both lists are improper with a common shorter prefix", () => {
      const result = prefix(
        Type.improperList([Type.integer(1), Type.integer(2), Type.integer(3)]),
        Type.improperList([Type.integer(1), Type.integer(4), Type.integer(3)]),
      );

      assertBoxedFalse(result);
    });

    it("raises FunctionClauseError if the first argument is not a list", () => {
      assertBoxedError(
        () => prefix(Type.atom("a"), list2),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.prefix/2", [Type.atom("a"), list2]),
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", () => {
      assertBoxedError(
        () => prefix(list2, Type.atom("a")),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.prefix/2", [list2, Type.atom("a")]),
      );
    });

    it("raises FunctionClauseError if the first argument is an improper list where everything but the last element is a prefix of the second proper list", () => {
      assertBoxedError(
        () =>
          prefix(
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ]),
            Type.list([Type.integer(1), Type.integer(2)]),
          ),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.prefix/2", [
          Type.integer(3),
          emptyList,
        ]),
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list where everything but the last element is a prefix of the first proper list", () => {
      assertBoxedError(
        () =>
          prefix(
            Type.list([Type.integer(1), Type.integer(2)]),
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ]),
          ),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.prefix/2", [
          emptyList,
          Type.integer(3),
        ]),
      );
    });

    it("raises FunctionClauseError if both lists are improper and have a common prefix made of everything but the last element", () => {
      assertBoxedError(
        () =>
          prefix(
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ]),
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(4),
            ]),
          ),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.prefix/2", [
          Type.integer(3),
          Type.integer(4),
        ]),
      );
    });

    it("raises FunctionClauseError if the first improper list would be a prefix of the second improper list had the first list been proper", () => {
      assertBoxedError(
        () =>
          prefix(
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
            ]),
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.integer(3),
              Type.integer(4),
            ]),
          ),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.prefix/2", [
          Type.integer(3),
          Type.improperList([Type.integer(3), Type.integer(4)]),
        ]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        prefix(atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "prefix", Type.list([atomAbc, emptyList])),
      ]);
    });

    it("error frame carries the walked tails in args for an improper list", () => {
      let caught;

      try {
        prefix(
          Type.improperList([integer1, integer2]),
          Type.list([integer1, integer2, integer3]),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "prefix",
          Type.list([integer2, Type.list([integer2, integer3])]),
        ),
      ]);
    });
  });

  describe("reverse/1", () => {
    const reverse = Erlang_Lists["reverse/1"];

    it("returns a list with the elements in the argument in reverse order", () => {
      const result = reverse(Type.list([integer1, integer2, integer3]));

      assert.deepStrictEqual(result, Type.list([integer3, integer2, integer1]));
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      assertBoxedError(
        () => reverse(atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.reverse/1", [atomAbc]),
      );
    });

    it("raises FunctionClauseError if the argument is a single-element improper list", () => {
      const list = Type.improperList([integer1, integer2]);

      assertBoxedError(
        () => reverse(list),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.reverse/1", [list]),
      );
    });

    it("raises ArgumentError if the argument is not a proper list", () => {
      const list = Type.improperList([integer1, integer2, integer3]);

      assertBoxedError(
        () => reverse(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the argument is a longer improper list", () => {
      const list = Type.improperList([
        integer1,
        integer2,
        integer3,
        integer4,
        atomX,
      ]);

      assertBoxedError(
        () => reverse(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a proper list"),
      );
    });

    it("error frame carries args for a non-list argument", () => {
      let caught;

      try {
        reverse(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "reverse", Type.list([atomAbc])),
      ]);
    });

    it("error frame carries the reversal state and error_info for an improper list", () => {
      const list = Type.improperList([
        integer1,
        integer2,
        integer3,
        integer4,
        atomX,
      ]);

      let caught;

      try {
        reverse(list);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "reverse",
          Type.list([
            Type.improperList([integer3, integer4, atomX]),
            Type.list([integer2, integer1]),
          ]),
          stdlibErrorInfo(),
        ),
      ]);
    });
  });

  describe("reverse/2", () => {
    const reverse = Erlang_Lists["reverse/2"];

    const list12 = Type.list([integer1, integer2]);
    const list34 = Type.list([integer3, integer4]);

    const improperList12 = Type.improperList([integer1, integer2]);
    const improperList34 = Type.improperList([integer3, integer4]);

    describe("1st arg = [1, 2]", () => {
      it("2nd arg = [3, 4]", () => {
        const expected = Type.list([integer2, integer1, integer3, integer4]);
        assert.deepStrictEqual(reverse(list12, list34), expected);
      });

      it("2nd arg = [3 | 4]", () => {
        const expected = Type.improperList([
          integer2,
          integer1,
          integer3,
          integer4,
        ]);
        assert.deepStrictEqual(reverse(list12, improperList34), expected);
      });

      it("2nd arg = []", () => {
        const expected = Type.list([integer2, integer1]);
        assert.deepStrictEqual(reverse(list12, emptyList), expected);
      });

      it("2nd arg = 5", () => {
        const expected = Type.improperList([integer2, integer1, integer5]);
        assert.deepStrictEqual(reverse(list12, integer5), expected);
      });
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("shares a proper 2nd arg as the tail of the result", () => {
      assert.strictEqual(Type.listDrop(reverse(list12, list34), 2), list34);
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("shares an improper 2nd arg as the tail of the result", () => {
      assert.strictEqual(
        Type.listDrop(reverse(list12, improperList34), 2),
        improperList34,
      );
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("returns the 2nd arg itself when the 1st arg is empty", () => {
      assert.strictEqual(reverse(emptyList, list34), list34);
    });

    it("1st arg is an improper list", () => {
      assertBoxedError(
        () => reverse(improperList12, list34),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a proper list"),
      );
    });

    describe("1st arg = []", () => {
      it("2nd arg = [3, 4]", () => {
        assert.deepStrictEqual(reverse(emptyList, list34), list34);
      });

      it("2nd arg = [3 | 4]", () => {
        assert.deepStrictEqual(
          reverse(emptyList, improperList34),
          improperList34,
        );
      });

      it("2nd arg = []", () => {
        assert.deepStrictEqual(reverse(emptyList, emptyList), emptyList);
      });

      it("2nd arg = 5", () => {
        assert.deepStrictEqual(reverse(emptyList, integer5), integer5);
      });
    });

    it("1st arg is not a list", () => {
      assertBoxedError(
        () => reverse(integer5, list34),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        reverse(integer5, list34);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "reverse",
          Type.list([integer5, list34]),
          stdlibErrorInfo(),
        ),
      ]);
    });
  });

  describe("seq/2", () => {
    const seq = Erlang_Lists["seq/2"];

    it("delegates to seq/3 with increment = 1", () => {
      const result = seq(Type.integer(3), Type.integer(5));

      const expected = Erlang_Lists["seq/3"](
        Type.integer(3),
        Type.integer(5),
        Type.integer(1),
      );

      assert.deepStrictEqual(result, expected);
    });

    it("raises FunctionClauseError if the first argument is not an integer", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.seq/2", [
        Type.atom("abc"),
        Type.integer(5),
      ]);

      assertBoxedError(
        () => seq(Type.atom("abc"), Type.integer(5)),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is not an integer", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.seq/2", [
        Type.integer(1),
        Type.atom("abc"),
      ]);

      assertBoxedError(
        () => seq(Type.integer(1), Type.atom("abc")),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError when from > to + 1", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.seq/2", [
        Type.integer(10),
        Type.integer(5),
      ]);

      assertBoxedError(
        () => seq(Type.integer(10), Type.integer(5)),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        seq(atomAbc, Type.integer(5));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "seq", Type.list([atomAbc, Type.integer(5)])),
      ]);
    });
  });

  describe("seq/3", () => {
    const seq = Erlang_Lists["seq/3"];

    it("generates ascending sequence with increment 1", () => {
      const result = seq(Type.integer(3), Type.integer(5), Type.integer(1));

      const expected = Type.list([
        Type.integer(3),
        Type.integer(4),
        Type.integer(5),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates ascending sequence with increment 2", () => {
      const result = seq(Type.integer(1), Type.integer(10), Type.integer(2));

      const expected = Type.list([
        Type.integer(1),
        Type.integer(3),
        Type.integer(5),
        Type.integer(7),
        Type.integer(9),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates ascending sequence from negative to positive", () => {
      const result = seq(Type.integer(-5), Type.integer(5), Type.integer(2));

      const expected = Type.list([
        Type.integer(-5),
        Type.integer(-3),
        Type.integer(-1),
        Type.integer(1),
        Type.integer(3),
        Type.integer(5),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates descending sequence with negative increment", () => {
      const result = seq(Type.integer(10), Type.integer(5), Type.integer(-1));

      const expected = Type.list([
        Type.integer(10),
        Type.integer(9),
        Type.integer(8),
        Type.integer(7),
        Type.integer(6),
        Type.integer(5),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates descending sequence with negative increment of -2", () => {
      const result = seq(Type.integer(10), Type.integer(1), Type.integer(-2));

      const expected = Type.list([
        Type.integer(10),
        Type.integer(8),
        Type.integer(6),
        Type.integer(4),
        Type.integer(2),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates descending sequence in negative range", () => {
      const result = seq(Type.integer(-1), Type.integer(-10), Type.integer(-2));

      const expected = Type.list([
        Type.integer(-1),
        Type.integer(-3),
        Type.integer(-5),
        Type.integer(-7),
        Type.integer(-9),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates single element sequence when from equals to", () => {
      const result = seq(Type.integer(5), Type.integer(5), Type.integer(1));
      const expected = Type.list([Type.integer(5)]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates single element sequence when from equals to with increment 0", () => {
      const result = seq(Type.integer(5), Type.integer(5), Type.integer(0));
      const expected = Type.list([Type.integer(5)]);

      assert.deepStrictEqual(result, expected);
    });

    it("generates empty sequence if from > to with positive increment", () => {
      const result = seq(Type.integer(10), Type.integer(6), Type.integer(4));
      const expected = Type.list();

      assert.deepStrictEqual(result, expected);
    });

    it("generates empty sequence when from - incr equals to (boundary case)", () => {
      const result = seq(Type.integer(3), Type.integer(2), Type.integer(1));
      const expected = Type.list();

      assert.deepStrictEqual(result, expected);
    });

    it("generates empty sequence if from < to with negative increment", () => {
      const result = seq(Type.integer(6), Type.integer(7), Type.integer(-1));
      const expected = Type.list();

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the first argument is not an integer", () => {
      assertBoxedError(
        () => seq(Type.atom("abc"), Type.integer(5), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument is not an integer", () => {
      assertBoxedError(
        () => seq(Type.integer(1), Type.atom("abc"), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the third argument is not an integer", () => {
      assertBoxedError(
        () => seq(Type.integer(1), Type.integer(5), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not an integer"),
      );
    });

    it("raises ArgumentError if from > to with positive increment", () => {
      assertBoxedError(
        () => seq(Type.integer(10), Type.integer(1), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a negative increment"),
      );
    });

    it("raises ArgumentError if from < to with negative increment", () => {
      assertBoxedError(
        () => seq(Type.integer(1), Type.integer(10), Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a positive increment"),
      );
    });

    it("raises ArgumentError if increment is 0", () => {
      assertBoxedError(
        () => seq(Type.integer(1), Type.integer(5), Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a positive increment"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        seq(integer1, integer5, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "seq",
          Type.list([integer1, integer5, atomAbc]),
          stdlibErrorInfo(),
        ),
      ]);
    });
  });

  describe("sort/1", () => {
    const sort = Erlang_Lists["sort/1"];

    it("sorts items in the list", () => {
      const list = Type.list([
        Type.atom("a"),
        Type.integer(4),
        Type.float(3.0),
        Type.atom("b"),
        Type.integer(1),
        Type.float(2.0),
      ]);

      assert.deepStrictEqual(
        sort(list),
        Type.list([
          Type.integer(1),
          Type.float(2.0),
          Type.float(3.0),
          Type.integer(4),
          Type.atom("a"),
          Type.atom("b"),
        ]),
      );
    });

    it("raises FunctionClauseError if the argument is not a list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.sort/1", [
        Type.atom("abc"),
      ]);

      assertBoxedError(
        () => sort(Type.atom("abc")),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the argument is an improper list", () => {
      assertBoxedError(
        () => sort(improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.split_1/5", [
          integer1,
          integer2,
          integer3,
          emptyList,
          emptyList,
        ]),
      );
    });

    it("raises FunctionClauseError in split_2 if the first comparison is false", () => {
      const list = Type.improperList([integer2, integer1, atomX]);

      assertBoxedError(
        () => sort(list),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.split_2/5", [
          integer2,
          integer1,
          atomX,
          emptyList,
          emptyList,
        ]),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        sort(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "sort", Type.list([atomAbc])),
      ]);
    });

    it("error frame carries the split state in args for a two-element improper list", () => {
      let caught;

      try {
        sort(improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "split_1",
          Type.list([integer1, integer2, integer3, emptyList, emptyList]),
        ),
      ]);
    });
  });

  describe("sort/2", () => {
    const sort = Erlang_Lists["sort/2"];

    const fun = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.variablePattern("a"),
            Type.variablePattern("b"),
          ],
          guards: [],
          body: (context) => {
            return Erlang["=</2"](context.vars.a, context.vars.b);
          },
        },
      ],
      contextFixture(),
    );

    it("sorts list using custom comparison function", () => {
      const list = Type.list([integer3, integer1, integer4, integer2]);

      const result = sort(fun, list);
      const expected = Type.list([integer1, integer2, integer3, integer4]);

      assert.deepStrictEqual(result, expected);
    });

    it("returns empty list when sorting empty list", () => {
      const result = sort(fun, emptyList);

      assert.deepStrictEqual(result, emptyList);
    });

    it("returns same list when sorting single element list", () => {
      const list = Type.list([integer5]);
      const result = sort(fun, list);

      assert.deepStrictEqual(result, list);
    });

    it("returns same list when already sorted", () => {
      const list = Type.list([integer1, integer2, integer3, integer4]);
      const result = sort(fun, list);

      assert.deepStrictEqual(result, list);
    });

    it("preserves duplicate elements", () => {
      const list = Type.list([
        integer3,
        integer1,
        integer2,
        integer1,
        integer3,
      ]);

      const result = sort(fun, list);

      const expected = Type.list([
        integer1,
        integer1,
        integer2,
        integer3,
        integer3,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("sorts list in reverse order", () => {
      const reverseFun = Type.anonymousFunction(
        2,
        [
          {
            params: (_context) => [
              Type.variablePattern("a"),
              Type.variablePattern("b"),
            ],
            guards: [],
            body: (context) => {
              return Erlang[">=/2"](context.vars.a, context.vars.b);
            },
          },
        ],
        contextFixture(),
      );

      const list = Type.list([integer3, integer1, integer4, integer2]);

      const result = sort(reverseFun, list);
      const expected = Type.list([integer4, integer3, integer2, integer1]);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps equal elements in order for a less-or-equal fun", () => {
      const lessOrEqualKey = syncFunFixture(["a", "b"], (context) =>
        Erlang["=</2"](
          Type.tupleGet(context.vars.a, 0),
          Type.tupleGet(context.vars.b, 0),
        ),
      );

      assert.deepStrictEqual(
        sort(lessOrEqualKey, keyedPairsWithTies),
        Type.list([
          Type.tuple([integer0, atomB]),
          Type.tuple([integer0, atomD]),
          Type.tuple([integer1, atomA]),
          Type.tuple([integer1, atomC]),
          Type.tuple([integer1, atomE]),
        ]),
      );
    });

    it("reverses equal elements for a less-than fun", () => {
      const lessKey = syncFunFixture(["a", "b"], (context) =>
        Erlang["</2"](
          Type.tupleGet(context.vars.a, 0),
          Type.tupleGet(context.vars.b, 0),
        ),
      );

      assert.deepStrictEqual(
        sort(lessKey, keyedPairsWithTies),
        Type.list([
          Type.tuple([integer0, atomD]),
          Type.tuple([integer0, atomB]),
          Type.tuple([integer1, atomE]),
          Type.tuple([integer1, atomC]),
          Type.tuple([integer1, atomA]),
        ]),
      );
    });

    it("raises BadFunctionError if the first argument is not a function", () => {
      const expectedMessage = "expected a function, got: :abc";
      const list = Type.list([integer1, integer2]);

      assertBoxedError(
        () => sort(atomAbc, list),
        "BadFunctionError",
        expectedMessage,
      );
    });

    it("raises BadArityError if the first argument is a function with wrong arity", () => {
      const wrongArityFun = Type.anonymousFunction(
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
        contextFixture(),
      );

      const expectedMessage =
        /with arity 1 called with 2 arguments \(\d+, \d+\)/;

      const list = Type.list([integer1, integer2]);

      assertBoxedError(
        () => sort(wrongArityFun, list),
        "BadArityError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.sort/2", [
        fun,
        atomAbc,
      ]);

      assertBoxedError(
        () => sort(fun, atomAbc),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list with 2 elements", () => {
      const improperList = Type.improperList([integer1, integer2]);

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.sort/2", [
        fun,
        improperList,
      ]);

      assertBoxedError(
        () => sort(fun, improperList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list with at least 3 elements", () => {
      const expectedMessage = buildFunctionClauseErrorMsg(":lists.fsplit_1/6", [
        integer2,
        integer1,
        fun,
        integer3,
        emptyList,
        emptyList,
      ]);

      assertBoxedError(
        () => sort(fun, improperList),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises FunctionClauseError in fsplit_1 without args if the second argument is an improper list with more than 2 proper elements", () => {
      const list = Type.improperList([integer1, integer2, integer3, integer4]);

      assertBoxedError(
        () => sort(fun, list),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.fsplit_1/6"),
      );
    });

    it("raises FunctionClauseError in fsplit_2 if the first comparison is false", () => {
      const list = Type.improperList([integer2, integer1, atomX]);

      const expectedMessage = buildFunctionClauseErrorMsg(":lists.fsplit_2/6", [
        integer1,
        integer2,
        fun,
        atomX,
        emptyList,
        emptyList,
      ]);

      assertBoxedError(
        () => sort(fun, list),
        "FunctionClauseError",
        expectedMessage,
      );
    });

    it("raises CaseClauseError if the function returns a non-boolean", () => {
      const nonBooleanFun = syncFunFixture(["a", "b"], (_context) => atomX);

      assertBoxedError(
        () => sort(nonBooleanFun, Type.list([integer3, integer1, integer2])),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomX),
      );
    });

    it("raises CaseClauseError if the function returns a non-boolean for a two-element improper list", () => {
      const nonBooleanFun = syncFunFixture(["a", "b"], (_context) => atomX);

      assertBoxedError(
        () => sort(nonBooleanFun, improperList),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomX),
      );
    });

    it("raises CaseClauseError if the function returns a non-boolean for a longer improper list", () => {
      const nonBooleanFun = syncFunFixture(["a", "b"], (_context) => atomX);
      const list = Type.improperList([integer1, integer2, integer3, integer4]);

      assertBoxedError(
        () => sort(nonBooleanFun, list),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomX),
      );
    });

    it("error frame carries args", () => {
      let caught;

      try {
        sort(fun, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "sort", Type.list([fun, atomAbc])),
      ]);
    });

    it("error frame carries the split state in args for a two-element improper list", () => {
      let caught;

      try {
        sort(fun, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "lists",
          "fsplit_1",
          Type.list([integer2, integer1, fun, integer3, emptyList, emptyList]),
        ),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["left", "right"], (_context) =>
        Type.boolean(true),
      );

      assertCallbackCantWaitError(() =>
        Erlang_Lists["sort/2"](
          fun,
          Type.list([Type.integer(1), Type.integer(2)]),
        ),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("sort@async/2", () => {
    const sort = Erlang_Lists["sort@async/2"];

    const lessOrEqualKey = (context) =>
      Erlang["=</2"](
        Type.tupleGet(context.vars.a, 0),
        Type.tupleGet(context.vars.b, 0),
      );

    const lessKey = (context) =>
      Erlang["</2"](
        Type.tupleGet(context.vars.a, 0),
        Type.tupleGet(context.vars.b, 0),
      );

    const lessOrEqual = (context) =>
      Erlang["=</2"](context.vars.a, context.vars.b);

    it("sorts empty list", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqual);

      assert.deepStrictEqual(await sort(fun, emptyList), emptyList);
    });

    it("sorts list with a callback that returns a value", async () => {
      const fun = syncFunFixture(["a", "b"], lessOrEqual);
      const list = Type.list([integer3, integer1, integer2]);

      assert.deepStrictEqual(await sort(fun, list), properList);
    });

    it("waits for each callback that returns a promise", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqual);

      const list = Type.list([
        integer3,
        integer1,
        integer2,
        integer3,
        integer1,
      ]);

      assert.deepStrictEqual(
        await sort(fun, list),
        Type.list([integer1, integer1, integer2, integer3, integer3]),
      );
    });

    it("starts no comparison while another one is still running", async () => {
      let running = 0;
      let mostRunning = 0;

      const fun = Type.anonymousFunction(
        2,
        [
          {
            params: (_context) => [
              Type.variablePattern("a"),
              Type.variablePattern("b"),
            ],
            guards: [],
            body: async (context) => {
              running += 1;
              mostRunning = Math.max(mostRunning, running);

              await Promise.resolve();
              await Promise.resolve();

              running -= 1;

              return lessOrEqual(context);
            },
          },
        ],
        contextFixture(),
      );

      const list = Type.list([integer3, integer1, integer2, integer3]);

      assert.deepStrictEqual(
        await sort(fun, list),
        Type.list([integer1, integer2, integer3, integer3]),
      );

      assert.equal(mostRunning, 1);
    });

    it("keeps equal elements in order for a less-or-equal fun, as the server does", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqualKey);

      assert.deepStrictEqual(
        await sort(fun, keyedPairsWithTies),
        Type.list([
          Type.tuple([integer0, atomB]),
          Type.tuple([integer0, atomD]),
          Type.tuple([integer1, atomA]),
          Type.tuple([integer1, atomC]),
          Type.tuple([integer1, atomE]),
        ]),
      );
    });

    it("reverses equal elements for a less-than fun, as the server does", async () => {
      const fun = asyncFunFixture(["a", "b"], lessKey);

      assert.deepStrictEqual(
        await sort(fun, keyedPairsWithTies),
        Type.list([
          Type.tuple([integer0, atomD]),
          Type.tuple([integer0, atomB]),
          Type.tuple([integer1, atomE]),
          Type.tuple([integer1, atomC]),
          Type.tuple([integer1, atomA]),
        ]),
      );
    });

    it("raises BadFunctionError if the first argument is not a function", async () => {
      await assertBoxedErrorAsync(
        () => sort(atomAbc, list2),
        "BadFunctionError",
        "expected a function, got: :abc",
      );
    });

    it("raises BadArityError if the first argument is a function with wrong arity", async () => {
      await assertBoxedErrorAsync(
        () => sort(funArity1, list2),
        "BadArityError",
        /with arity 1 called with 2 arguments \(\d+, \d+\)/,
      );
    });

    it("raises FunctionClauseError if the second argument is not a list", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqual);

      await assertBoxedErrorAsync(
        () => sort(fun, atomAbc),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.sort/2", [fun, atomAbc]),
      );
    });

    it("raises FunctionClauseError if the second argument is an improper list with 2 elements", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqual);
      const list = Type.improperList([integer1, integer2]);

      await assertBoxedErrorAsync(
        () => sort(fun, list),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.sort/2", [fun, list]),
      );
    });

    it("raises FunctionClauseError in fsplit_1 after awaiting the first comparison if it's true", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqual);

      await assertBoxedErrorAsync(
        () => sort(fun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.fsplit_1/6", [
          integer2,
          integer1,
          fun,
          integer3,
          emptyList,
          emptyList,
        ]),
      );
    });

    it("raises FunctionClauseError in fsplit_2 after awaiting the first comparison if it's false", async () => {
      const fun = asyncFunFixture(["a", "b"], (_context) =>
        Type.boolean(false),
      );

      await assertBoxedErrorAsync(
        () => sort(fun, improperList),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.fsplit_2/6", [
          integer2,
          integer1,
          fun,
          integer3,
          emptyList,
          emptyList,
        ]),
      );
    });

    it("raises FunctionClauseError in fsplit_1 without args if the second argument is an improper list with more than 2 proper elements", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqual);
      const list = Type.improperList([integer1, integer2, integer3, integer4]);

      await assertBoxedErrorAsync(
        () => sort(fun, list),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg(":lists.fsplit_1/6"),
      );
    });

    it("raises CaseClauseError if a callback resolves to a non-boolean", async () => {
      const fun = asyncFunFixture(["a", "b"], (_context) => atomX);

      await assertBoxedErrorAsync(
        () => sort(fun, Type.list([integer3, integer1, integer2])),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomX),
      );
    });

    it("raises CaseClauseError if a callback resolves to a non-boolean for a two-element improper list", async () => {
      const fun = asyncFunFixture(["a", "b"], (_context) => atomX);

      await assertBoxedErrorAsync(
        () => sort(fun, improperList),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomX),
      );
    });

    it("raises CaseClauseError if a callback resolves to a non-boolean for a longer improper list", async () => {
      const fun = asyncFunFixture(["a", "b"], (_context) => atomX);
      const list = Type.improperList([integer1, integer2, integer3, integer4]);

      await assertBoxedErrorAsync(
        () => sort(fun, list),
        "CaseClauseError",
        buildCaseClauseErrorMsg(atomX),
      );
    });

    it("error frame carries args", async () => {
      const fun = asyncFunFixture(["a", "b"], lessOrEqual);
      const caught = await catchAsync(() => sort(fun, atomAbc));

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("lists", "sort", Type.list([fun, atomAbc])),
      ]);
    });
  });

  describe("suffix/2", () => {
    const suffix = Erlang_Lists["suffix/2"];

    it("the first one-element list is a suffix of the second list", () => {
      const result = suffix(Type.list([integer3]), list3);

      assertBoxedTrue(result);
    });

    it("the first multiple-element list is a suffix of the second list", () => {
      const result = suffix(Type.list([integer2, integer3]), list3);

      assertBoxedTrue(result);
    });

    it("the lists are the same", () => {
      const result = suffix(list2, list2);

      assertBoxedTrue(result);
    });

    it("both lists contain the same single element", () => {
      const result = suffix(list1, list1);

      assertBoxedTrue(result);
    });

    it("both lists are empty", () => {
      const result = suffix(Type.list(), Type.list());

      assertBoxedTrue(result);
    });

    it("the first list is empty", () => {
      const result = suffix(Type.list(), list2);

      assertBoxedTrue(result);
    });

    it("the first list is longer than the second list", () => {
      const result = suffix(list2, list1);

      assertBoxedFalse(result);
    });

    it("the first list is a prefix but not a suffix of the second list", () => {
      const result = suffix(list2, list3);

      assertBoxedFalse(result);
    });

    it("the first list has an element that differs from the corresponding element in the second list", () => {
      const result = suffix(
        Type.list([integer1, integer3]),
        Type.list([integer2, integer3]),
      );

      assertBoxedFalse(result);
    });

    it("raises ArgumentError if the first argument is not a list", () => {
      assertBoxedError(
        () => suffix(atomA, list2),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the second argument is not a list", () => {
      assertBoxedError(
        () => suffix(list2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the first argument is an improper list", () => {
      assertBoxedError(
        () => suffix(improperList, list3),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the second argument is an improper list", () => {
      assertBoxedError(
        () => suffix(list2, improperList),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("error frame carries args and error_info for a non-list first argument", () => {
      let caught;

      try {
        suffix(atomAbc, emptyList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame("erlang", "length", Type.list([atomAbc]), ertsErrorInfo()),
      ]);
    });

    it("error frame carries args and error_info for an improper second argument", () => {
      let caught;

      try {
        suffix(emptyList, improperList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        errorFrame(
          "erlang",
          "length",
          Type.list([improperList]),
          ertsErrorInfo(),
        ),
      ]);
    });
  });
});
