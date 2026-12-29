"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertBoxedFalse,
  assertBoxedTrue,
  assertCallbackCantWaitError,
  asyncFunFixture,
  clauseFunFixture,
  waitingFunFixture,
  buildArgumentErrorMsg,
  buildCaseClauseErrorMsg,
  buildFunctionClauseErrorMsg,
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
const float2 = Type.float(2.0);
const float3 = Type.float(3.0);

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

const list2 = Type.list([Type.integer(1), Type.integer(2)]);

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

const ertsErrorInfo = () =>
  Type.map([[Type.atom("module"), Type.atom("erl_erts_errors")]]);

const stdlibErrorInfo = () =>
  Type.map([[Type.atom("module"), Type.atom("erl_stdlib_errors")]]);

describe("Erlang_Lists", () => {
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

  describe("foldr/3", () => {
    const foldr = Erlang_Lists["foldr/3"];

    const fun = clauseFunFixture(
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

    // OTP's version recurses to the end of the list before it calls the fun, so
    // compiled as waiting code it would run out of the JS stack here.
    it("waits for the callbacks on a list of 50,000 items", async () => {
      const items = Array.from({length: 50_000}, (_item, index) =>
        Type.integer(index),
      );

      const lastSeenFun = clauseFunFixture(
        2,
        [
          {
            params: (_context) => [
              Type.variablePattern("elem"),
              Type.variablePattern("acc"),
            ],
            guards: [],
            body: async (context) => {
              await null;
              return context.vars.elem;
            },
          },
        ],
        contextFixture(),
      );

      const result = await foldr(lastSeenFun, acc, Type.list(items));

      assert.deepStrictEqual(result, integer0);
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
});
