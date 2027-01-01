"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  buildArgumentErrorMsg,
  buildFunctionClauseErrorMsg,
  buildMultiArgumentErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
  sinon,
  waitingFunFixture,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import * as Elixir_ErlangError from "../../../assets/js/elixir/erlang_error.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/erlang_error_test.exs
// Always update both together.

const APPLY_HINT =
  "If you are using Kernel.apply/3, make sure the module is an atom. ";

const a = Type.atom("a");
const abc = Type.bitstring("abc");
const b = Type.atom("b");
const int1 = Type.integer(1);
const int2 = Type.integer(2);
const int3 = Type.integer(3);
const myFun = Type.atom("my_fun");
const myKey = Type.atom("my_key");
const myModule = Type.atom("my_module");
const nil = Type.nil();

const binary = (text) => Type.bitstring(text);

const exception = (aliasStr, fields = {}) =>
  Type.struct(aliasStr, [
    [Type.atom("__exception__"), Type.boolean(true)],
    ...Object.entries(fields).map(([name, value]) => [Type.atom(name), value]),
  ]);

const erlangError = (original, reason = nil) =>
  exception("ErlangError", {original, reason});

const errorInfoOpts = (pairs) =>
  Type.keywordList([
    [
      Type.atom("error_info"),
      Type.map(pairs.map(([key, value]) => [Type.atom(key), value])),
    ],
  ]);

const frame = (module, fun, arityOrArgs, opts = Type.list()) =>
  Type.tuple([
    module,
    fun,
    Array.isArray(arityOrArgs) ? Type.list(arityOrArgs) : arityOrArgs,
    opts,
  ]);

const normalize = (reason, ...frames) =>
  Elixir_ErlangError["normalize/2"](
    typeof reason === "string" ? Type.atom(reason) : reason,
    Type.list(frames),
  );

const pair = (tag, ...terms) => Type.tuple([Type.atom(tag), ...terms]);

describe("Elixir_ErlangError", () => {
  describe("normalize/2", () => {
    const fourArgs = [a, b, Type.atom("c"), Type.atom("d")];

    // Fragments are [key, value] pairs, with an atom's text for an atom key.
    const fragmentsMap = (pairs) =>
      Type.map(
        pairs.map(([key, value]) => [
          typeof key === "string" ? Type.atom(key) : Type.integer(key),
          value,
        ]),
      );

    const normalizeWithFormatter = (reason, formatter, args = fourArgs) => {
      globalThis.Elixir_MyFormatter = {"format_error/2": formatter};

      return normalize(
        reason,
        frame(
          myModule,
          myFun,
          args,
          errorInfoOpts([["module", Type.alias("MyFormatter")]]),
        ),
      );
    };

    const normalizeWithFragments = (reason, pairs, args) =>
      normalizeWithFormatter(reason, () => fragmentsMap(pairs), args);

    afterEach(() => {
      delete globalThis.Elixir_MyFormatter;
    });

    describe("atom reasons", () => {
      const functionClauseError = (module, fun, arity) =>
        exception("FunctionClauseError", {
          args: nil,
          arity,
          clauses: nil,
          function: fun,
          kind: nil,
          module,
        });

      const undefinedFunctionError = (module, fun, arity) =>
        exception("UndefinedFunctionError", {
          arity,
          function: fun,
          message: nil,
          module,
          reason: nil,
        });

      it(":badarg, without a frame", () => {
        assert.deepStrictEqual(
          normalize("badarg"),
          Type.errorStruct("ArgumentError", "argument error"),
        );
      });

      it(":badarg, with details of args", () => {
        const result = normalizeWithFragments("badarg", [
          [1, binary("one")],
          [2, Type.atom("two")],
          [3, Type.list([binary("th"), Type.integer(114), binary("ee")])],
          [4, binary("four")],
          [5, binary("five")],
        ]);

        assertBoxedStrictEqual(
          result,
          Type.errorStruct(
            "ArgumentError",
            buildMultiArgumentErrorMsg([
              [1, "one"],
              [2, "two"],
              [3, "three"],
              [4, "four"],
            ]),
          ),
        );
      });

      it(":badarg, with details of args and an arity in the frame", () => {
        const result = normalizeWithFragments(
          "badarg",
          [
            [1, binary("one")],
            [2, binary("two")],
          ],
          int1,
        );

        assert.deepStrictEqual(
          result,
          Type.errorStruct(
            "ArgumentError",
            buildMultiArgumentErrorMsg([[1, "one"]]),
          ),
        );
      });

      it(":badarg, with a detail that is not valid UTF-8", () => {
        const result = normalizeWithFragments("badarg", [
          [1, Bitstring.fromBytes([255])],
        ]);

        const expectedMessage = Bitstring.concat([
          binary(
            "errors were found at the given arguments:\n\n  * 1st argument: ",
          ),
          Bitstring.fromBytes([255]),
          binary("\n"),
        ]);

        assert.isTrue(
          Interpreter.isStrictlyEqual(
            result,
            exception("ArgumentError", {message: expectedMessage}),
          ),
        );
      });

      it(":badarg, with a general detail", () => {
        const result = normalizeWithFragments("badarg", [
          ["general", Type.list([binary("gen"), Type.integer(233)])],
        ]);

        assertBoxedStrictEqual(
          result,
          Type.errorStruct(
            "ArgumentError",
            "errors were found at the given arguments: gené",
          ),
        );
      });

      it(":badarg, with a general detail and details of args", () => {
        const result = normalizeWithFragments("badarg", [
          [1, binary("one")],
          ["general", binary("gen")],
        ]);

        assert.deepStrictEqual(
          result,
          Type.errorStruct(
            "ArgumentError",
            buildMultiArgumentErrorMsg([[1, "one"]]),
          ),
        );
      });

      it(":badarg, with a reason of the formatter", () => {
        const result = normalizeWithFragments("badarg", [
          ["general", binary("gen")],
          ["reason", binary("my reason")],
        ]);

        assert.deepStrictEqual(
          result,
          Type.errorStruct("ArgumentError", "my reason: gen"),
        );
      });

      it(":badarg, with a reason of the formatter that is not a binary", () => {
        const normalizeWithReason = (reason) =>
          normalizeWithFragments("badarg", [
            ["general", binary("gen")],
            ["reason", reason],
          ]);

        assertBoxedError(
          () => normalizeWithReason(Type.atom("my_reason")),
          "ArgumentError",
          "construction of binary failed: segment 1 of type 'binary': expected a binary but got: :my_reason",
        );

        assertBoxedError(
          () => normalizeWithReason(Type.bitstring([0, 0, 1])),
          "ArgumentError",
          "construction of binary failed: segment 1 of type 'binary': the size of the value <<1::size(3)>> is not a multiple of the unit for the segment",
        );
      });

      it(":badarg, with a formatter and args that are not a proper list", () => {
        for (const args of [nil, Type.improperList([int1, int2])]) {
          assertBoxedError(
            () =>
              normalizeWithFragments(
                "badarg",
                [["general", binary("gen")]],
                args,
              ),
            "ArgumentError",
            buildArgumentErrorMsg(1, "not a list"),
          );
        }
      });

      it(":badarg, with no details", () => {
        const expected = Type.errorStruct("ArgumentError", "argument error");

        assert.deepStrictEqual(normalizeWithFragments("badarg", []), expected);

        assert.deepStrictEqual(
          normalizeWithFragments("badarg", [["general", nil]]),
          expected,
        );

        assert.deepStrictEqual(
          normalizeWithFragments("badarg", [["reason", binary("my reason")]]),
          expected,
        );

        assert.deepStrictEqual(
          normalize(
            "badarg",
            frame(
              myModule,
              myFun,
              int1,
              Type.keywordList([[Type.atom("error_info"), int1]]),
            ),
          ),
          expected,
        );

        for (const opts of [
          nil,
          Type.map(),
          Type.map([[Type.atom("error_info"), int1]]),
        ]) {
          assert.deepStrictEqual(
            normalize("badarg", frame(myModule, myFun, int1, opts)),
            expected,
          );
        }
      });

      it(":badarith", () => {
        assert.deepStrictEqual(
          normalize("badarith"),
          Type.errorStruct(
            "ArithmeticError",
            "bad argument in arithmetic expression",
          ),
        );
      });

      it(":cond_clause", () => {
        assert.deepStrictEqual(
          normalize("cond_clause"),
          exception("CondClauseError"),
        );
      });

      it(":function_clause, with args in the frame", () => {
        assert.deepStrictEqual(
          normalize(
            "function_clause",
            frame(Type.alias("MyModule"), myFun, [int1, int2]),
          ),
          functionClauseError(Type.alias("MyModule"), myFun, int2),
        );
      });

      it(":function_clause, with an arity in the frame", () => {
        assert.deepStrictEqual(
          normalize(
            "function_clause",
            frame(Type.alias("MyModule"), myFun, int3),
          ),
          functionClauseError(Type.alias("MyModule"), myFun, int3),
        );
      });

      it(":function_clause, without a frame", () => {
        assert.deepStrictEqual(
          normalize("function_clause"),
          functionClauseError(nil, nil, nil),
        );
      });

      it(":system_limit, with details", () => {
        assert.deepStrictEqual(
          normalizeWithFragments("system_limit", [[1, binary("one")]]),
          Type.errorStruct(
            "SystemLimitError",
            "a system limit has been reached due to errors at the given arguments:\n\n  * 1st argument: one\n",
          ),
        );
      });

      it(":system_limit, without details", () => {
        assert.deepStrictEqual(
          normalize("system_limit"),
          Type.errorStruct(
            "SystemLimitError",
            "a system limit has been reached",
          ),
        );
      });

      it(":undef, with args in the frame", () => {
        assert.deepStrictEqual(
          normalize(
            "undef",
            frame(Type.alias("MyModule"), myFun, [int1, int2]),
          ),
          undefinedFunctionError(Type.alias("MyModule"), myFun, int2),
        );
      });

      it(":undef, with an arity in the frame", () => {
        assert.deepStrictEqual(
          normalize("undef", frame(Type.alias("MyModule"), myFun, int3)),
          undefinedFunctionError(Type.alias("MyModule"), myFun, int3),
        );
      });

      it(":undef, with args in the frame that are not a proper list", () => {
        const args = Type.improperList([int1, int2]);

        assertBoxedError(
          () => normalize("undef", frame(Type.alias("MyModule"), myFun, args)),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a list"),
        );
      });

      it(":undef, without a frame", () => {
        assert.deepStrictEqual(
          normalize("undef"),
          undefinedFunctionError(nil, nil, nil),
        );
      });
    });

    describe(":badarg of apply/3", () => {
      const assertMessage = (module, fun, args, expected) =>
        assert.deepStrictEqual(
          normalize(
            "badarg",
            frame(Type.atom("erlang"), Type.atom("apply"), [module, fun, args]),
          ),
          Type.errorStruct("ArgumentError", expected),
        );

      it("a map with the function's name as a key", () => {
        assertMessage(
          Type.map([[myKey, int1]]),
          myKey,
          Type.list(),
          `you attempted to apply a function named :my_key on a map/struct. ${APPLY_HINT}If you are using the dot syntax, ensure there are no parentheses after the field name, such as map.my_key`,
        );
      });

      it("a map with nil as a key", () => {
        assertMessage(
          Type.map([[nil, int1]]),
          nil,
          Type.list(),
          `you attempted to apply a function named nil on a map/struct. ${APPLY_HINT}If you are using the dot syntax, ensure there are no parentheses after the field name, such as map.`,
        );
      });

      it("a map with a function under the function's name", () => {
        const fun = clauseFunFixture(
          0,
          [{params: () => [], guards: [], body: () => int1}],
          contextFixture(),
        );

        assertMessage(
          Type.map([[myKey, fun]]),
          myKey,
          Type.list(),
          `you attempted to apply a function named :my_key on a map/struct. ${APPLY_HINT}If you are trying to invoke an anonymous function in a map/struct, add a dot between the function name and the parenthesis: map.my_key.()`,
        );
      });

      it("no args", () => {
        assertMessage(
          Type.map([[myKey, int1]]),
          myFun,
          Type.list(),
          `you attempted to apply a function named :my_fun on %{my_key: 1}. ${APPLY_HINT}If you are using the dot syntax, such as module.function(), make sure the left-hand side of the dot is an atom representing a module`,
        );
      });

      it("args", () => {
        assertMessage(
          abc,
          myFun,
          Type.list([int1]),
          'you attempted to apply a function on "abc". Modules (the first argument of apply) must always be an atom',
        );
      });

      it("a function name that is not an atom", () => {
        assertMessage(
          int1,
          int2,
          Type.list(),
          "you attempted to apply a function on 1. Modules (the first argument of apply) must always be an atom",
        );
      });

      it("a module that is an atom", () => {
        assertMessage(myModule, myFun, int1, "argument error");
      });

      it("an arity in the frame", () => {
        assert.deepStrictEqual(
          normalize(
            "badarg",
            frame(Type.atom("erlang"), Type.atom("apply"), int3),
          ),
          Type.errorStruct("ArgumentError", "argument error"),
        );
      });

      it("args in the frame that are not a proper list", () => {
        const args = Type.improperList([int1, Type.atom("f"), Type.atom("x")]);

        assert.deepStrictEqual(
          normalize(
            "badarg",
            frame(Type.atom("erlang"), Type.atom("apply"), args),
          ),
          Type.errorStruct("ArgumentError", "argument error"),
        );
      });
    });

    describe("tuple reasons", () => {
      const keyError = (key, term, message = nil) =>
        exception("KeyError", {key, message, term});

      it("{:badarg, term}", () => {
        assert.deepStrictEqual(
          normalize(pair("badarg", abc)),
          Type.errorStruct("ArgumentError", 'argument error: "abc"'),
        );
      });

      it("{:badarity, {function, args}}", () => {
        const args = Type.list([int1, int2]);

        assert.deepStrictEqual(
          normalize(pair("badarity", Type.tuple([myFun, args]))),
          exception("BadArityError", {args, function: myFun}),
        );
      });

      it("{:badarity, term}, not a pair", () => {
        const reason = pair("badarity", int1);

        assert.deepStrictEqual(normalize(reason), erlangError(reason));
      });

      it("{:badbool, operator, term}", () => {
        const operator = Type.atom("and");

        assert.deepStrictEqual(
          normalize(pair("badbool", operator, int1)),
          exception("BadBooleanError", {operator, term: int1}),
        );
      });

      it("{:badfun, term}", () => {
        assert.deepStrictEqual(
          normalize(pair("badfun", int1)),
          exception("BadFunctionError", {term: int1}),
        );
      });

      it("{:badkey, key}, with the map in the frame", () => {
        const map = Type.map([[a, int1]]);
        const mapModule = Type.alias("Map");
        const maps = Type.atom("maps");

        const frames = [
          frame(mapModule, Type.atom("get_and_update!"), [map, b, myFun]),
          frame(mapModule, Type.atom("update!"), [map, b, myFun]),
          frame(Type.atom("erlang"), Type.atom("map_get"), [b, map]),
          frame(maps, Type.atom("get"), [b, map]),
          frame(maps, Type.atom("update"), [b, int2, map]),
        ];

        for (const mapFrame of frames) {
          assert.deepStrictEqual(
            normalize(pair("badkey", b), mapFrame),
            keyError(b, map),
          );
        }
      });

      it("{:badkey, key}, without the map in the frame", () => {
        const expected = keyError(b, nil);
        const get = Type.atom("get");
        const maps = Type.atom("maps");
        const reason = pair("badkey", b);

        assert.deepStrictEqual(normalize(reason), expected);

        assert.deepStrictEqual(
          normalize(reason, frame(maps, get, int2)),
          expected,
        );

        assert.deepStrictEqual(
          normalize(reason, frame(maps, get, [b, Type.map(), int1])),
          expected,
        );

        const improperArgs = Type.improperList([b, Type.map()]);

        assert.deepStrictEqual(
          normalize(reason, frame(maps, get, improperArgs)),
          expected,
        );

        // Joined with a dot, the names are the same as those of Map.update!/3.
        assert.deepStrictEqual(
          normalize(
            reason,
            frame(Type.atom("Elixir"), Type.atom("Map.update!"), [
              Type.map(),
              b,
              myFun,
            ]),
          ),
          expected,
        );
      });

      it("{:badkey, key, map}", () => {
        const map = Type.map([[a, int1]]);

        assert.deepStrictEqual(
          normalize(pair("badkey", b, map)),
          keyError(b, map),
        );
      });

      it("{:badkey, key, term}, not a map", () => {
        const term = Type.list([int1, int2]);

        const message = binary(
          "key :b not found in: [1, 2]\n\nIf you are using the dot syntax, such as map.field, make sure the left-hand side of the dot is a map",
        );

        assert.deepStrictEqual(
          normalize(pair("badkey", b, term)),
          keyError(b, term, message),
        );
      });

      it("{:badkey, key, term}, not a map, with more items than inspect/2 shows", () => {
        const term = Type.list(
          Array.from({length: 300}, (_item, index) => Type.integer(index + 1)),
        );

        const result = normalize(pair("badkey", b, term));

        assert.include(
          Bitstring.toText(Type.mapGet(result, Type.atom("message"))),
          " 300]\n\n",
        );
      });

      it("{:badmap, term}", () => {
        assert.deepStrictEqual(
          normalize(pair("badmap", int1)),
          exception("BadMapError", {term: int1}),
        );
      });

      it("{:badmatch, term}", () => {
        assert.deepStrictEqual(
          normalize(pair("badmatch", int1)),
          exception("MatchError", {term: int1}),
        );
      });

      // Elixir 1.20 has neither the exception nor the clause.
      it("{:badstruct, struct, term}", () => {
        const struct = Type.alias("MyStruct");
        const reason = pair("badstruct", struct, int1);

        assert.deepStrictEqual(normalize(reason), erlangError(reason));

        globalThis.Elixir_BadStructError = {};

        try {
          assert.deepStrictEqual(
            normalize(reason),
            exception("BadStructError", {struct, term: int1}),
          );
        } finally {
          delete globalThis.Elixir_BadStructError;
        }
      });

      it("{:case_clause, term}", () => {
        assert.deepStrictEqual(
          normalize(pair("case_clause", int1)),
          exception("CaseClauseError", {term: int1}),
        );
      });

      it("{:else_clause, term}", () => {
        assert.deepStrictEqual(
          normalize(pair("else_clause", int1)),
          exception("WithClauseError", {term: int1}),
        );
      });

      it("{:try_clause, term}", () => {
        assert.deepStrictEqual(
          normalize(pair("try_clause", int1)),
          exception("TryClauseError", {term: int1}),
        );
      });
    });

    describe("other reasons", () => {
      it("without details", () => {
        const reasons = [
          Type.atom("my_reason"),
          nil,
          int1,
          abc,
          Type.tuple(),
          pair("badarg"),
          pair("badmap", int1, int2),
          Type.tuple([binary("badmap"), int1]),
        ];

        for (const reason of reasons) {
          assert.deepStrictEqual(normalize(reason), erlangError(reason));
        }
      });

      it("with details of args", () => {
        assert.deepStrictEqual(
          normalizeWithFragments("my_reason", [
            [1, binary("one")],
            ["reason", binary("ignored")],
          ]),
          erlangError(
            Type.atom("my_reason"),
            binary(":\n\n  * 1st argument: one\n"),
          ),
        );
      });

      it("with a general detail", () => {
        const reason = pair("x", int1);

        assert.deepStrictEqual(
          normalizeWithFragments(reason, [["general", binary("gen")]]),
          erlangError(reason, binary(": gen")),
        );
      });
    });

    describe("the formatter", () => {
      const myReason = Type.atom("my_reason");

      it("the module of the frame, when the error_info has none", () => {
        globalThis.Elixir_MyFormatter = {
          "format_error/2": () => fragmentsMap([[1, binary("one")]]),
        };

        assert.deepStrictEqual(
          normalize(
            myReason,
            frame(Type.alias("MyFormatter"), myFun, [int1], errorInfoOpts([])),
          ),
          erlangError(myReason, binary(":\n\n  * 1st argument: one\n")),
        );
      });

      it("a module and a function of the first error_info", () => {
        const errorInfoKey = Type.atom("error_info");
        const lineOpt = Type.tuple([Type.atom("line"), int2]);

        const errorInfoPairs = [
          [Type.atom("module"), Type.alias("MyFormatter")],
          [Type.atom("function"), Type.atom("my_format")],
        ];

        const outerFrame = frame(Type.atom("x"), Type.atom("y"), int3);
        let receivedArgs;

        globalThis.Elixir_MyFormatter = {
          "my_format/2": (...args) => {
            receivedArgs = args;
            return fragmentsMap([[1, binary("one")]]);
          },
        };

        const result = normalize(
          myReason,
          frame(
            myModule,
            myFun,
            [int1],
            Type.list([
              lineOpt,
              Type.tuple([errorInfoKey, Type.map(errorInfoPairs)]),
              Type.tuple([errorInfoKey, int1]),
              Type.tuple([errorInfoKey, int2]),
            ]),
          ),
          outerFrame,
        );

        assert.deepStrictEqual(
          result,
          erlangError(myReason, binary(":\n\n  * 1st argument: one\n")),
        );

        const [receivedReason, receivedStacktrace] = receivedArgs;
        assert.equal(receivedReason, myReason);

        const [topFrame, ...outerFrames] = Type.listToArray(receivedStacktrace);
        assert.deepStrictEqual(outerFrames, [outerFrame]);

        const [module, fun, args, opts] = Type.tupleToArray(topFrame);
        assert.equal(module, myModule);
        assert.equal(fun, myFun);
        assert.deepStrictEqual(args, Type.list([int1]));

        const [errorInfoOpt, ...otherOpts] = Type.listToArray(opts);
        assert.deepStrictEqual(otherOpts, [lineOpt]);

        const printer = Type.mapGet(
          Type.tupleGet(errorInfoOpt, 1),
          Type.atom("pretty_printer"),
        );

        assert.deepStrictEqual(
          Interpreter.callAnonymousFunction(printer, [abc]),
          binary('"abc"'),
        );
      });

      it("with options that are not a list", () => {
        const errorInfoKey = Type.atom("error_info");
        const moduleField = [Type.atom("module"), Type.alias("MyFormatter")];
        const opts = Type.map([[errorInfoKey, Type.map([moduleField])]]);

        const inspectCapture = Interpreter.buildFunctionCapture(
          Type.alias("Kernel"),
          Type.atom("inspect"),
          1,
        );

        const fullErrorInfo = Type.map([
          moduleField,
          [Type.atom("pretty_printer"), inspectCapture],
        ]);

        assertBoxedError(
          () => normalize(myReason, frame(myModule, myFun, [int1], opts)),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg("Keyword.put/3", [
            opts,
            errorInfoKey,
            fullErrorInfo,
          ]),
        );
      });

      it("with options that are not all pairs", () => {
        const errorInfoKey = Type.atom("error_info");
        const x = Type.atom("x");
        const aOpt = Type.tuple([a, int1]);
        const lineOpt = Type.tuple([Type.atom("line"), int2]);
        const triple = Type.tuple([a, int1, int2]);

        const errorInfoOpt = Type.tuple([
          errorInfoKey,
          Type.map([[Type.atom("module"), Type.alias("MyFormatter")]]),
        ]);

        const cases = [
          [Type.list([lineOpt, x, errorInfoOpt]), Type.list([x, errorInfoOpt])],
          [Type.list([errorInfoOpt, lineOpt, x, aOpt]), Type.list([x, aOpt])],
          [Type.list([errorInfoOpt, triple]), Type.list([triple])],
          [Type.improperList([errorInfoOpt, lineOpt, x]), x],
        ];

        for (const [opts, rest] of cases) {
          assertBoxedError(
            () => normalize(myReason, frame(myModule, myFun, [int1], opts)),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg("Keyword.delete_key/2", [
              rest,
              errorInfoKey,
            ]),
          );
        }
      });

      it("not defined", () => {
        assert.deepStrictEqual(
          normalize(
            myReason,
            frame(myModule, myFun, [int1], errorInfoOpts([])),
          ),
          erlangError(myReason),
        );
      });

      it("raises", () => {
        const result = normalizeWithFormatter("my_raise", () =>
          Interpreter.raiseArgumentError("my error"),
        );

        assert.deepStrictEqual(result, erlangError(Type.atom("my_raise")));
        assert.isFalse(HologramBoxedError.deferring);
      });

      it("throws", () => {
        const thrown = new HologramBoxedError(
          Type.atom("my_throw"),
          Type.atom("throw"),
        );

        assert.throw(
          () =>
            normalizeWithFormatter("my_throw", () => {
              throw thrown;
            }),
          thrown,
        );

        assert.isFalse(HologramBoxedError.deferring);
      });

      it("exits", () => {
        const exit = new HologramBoxedError(
          Type.atom("my_exit"),
          Type.atom("exit"),
        );

        assert.throw(
          () =>
            normalizeWithFormatter("my_exit", () => {
              throw exit;
            }),
          exit,
        );
      });

      // Client-only: on the BEAM a formatter can wait in any call.
      it("waits, when the call can't wait for it", () => {
        const waiting = waitingFunFixture(["reason", "stacktrace"]);

        const result = normalizeWithFormatter("my_wait", (...args) =>
          Interpreter.callAnonymousFunctionSync(waiting, args),
        );

        assert.deepStrictEqual(result, erlangError(Type.atom("my_wait")));
      });

      it("returns a term that is not a map", () => {
        assertBoxedError(
          () => normalizeWithFormatter("my_list", () => Type.list([int1])),
          "BadMapError",
          "expected a map, got:\n\n    [1]\n",
        );
      });

      it("returns a term that is not a map, with args that are not a proper list", () => {
        for (const args of [nil, Type.improperList([int1, int2])]) {
          assertBoxedError(
            () =>
              normalizeWithFormatter("my_list", () => Type.list([int1]), args),
            "ArgumentError",
            buildArgumentErrorMsg(1, "not a list"),
          );
        }
      });
    });

    // Client-only: only the scheduler gives canWait.
    describe("with canWait", () => {
      const formatterOpts = errorInfoOpts([
        ["module", Type.alias("MyFormatter")],
      ]);

      const normalizeWaiting = (reason, ...frames) =>
        Elixir_ErlangError["normalize/2"](reason, Type.list(frames), true);

      // What the step of a WaitingCall that the port returns gives.
      const enterStep = (waitingCall) => {
        assert.instanceOf(waitingCall, WaitingCall);

        const waitingStep = sinon.fake((_frame, callable) => callable());
        const result = waitingCall.enter({waitingStep});

        assert.equal(waitingStep.firstCall.args[0].function, "error_info");

        return result;
      };

      const exceptions = [
        [
          "badarg",
          "ArgumentError",
          "message",
          "errors were found at the given arguments:\n\n  * 1st argument: one\n",
          "argument error",
        ],
        [
          "system_limit",
          "SystemLimitError",
          "message",
          "a system limit has been reached due to errors at the given arguments:\n\n  * 1st argument: one\n",
          "a system limit has been reached",
        ],
      ].map(([reason, aliasStr, field, detailed, plain]) => [
        Type.atom(reason),
        exception(aliasStr, {[field]: binary(detailed)}),
        exception(aliasStr, {[field]: binary(plain)}),
      ]);

      const myReason = Type.atom("my_reason");

      exceptions.push([
        myReason,
        erlangError(myReason, binary(":\n\n  * 1st argument: one\n")),
        erlangError(myReason),
      ]);

      for (const [reason, detailed, plain] of exceptions) {
        const reasonText = Type.atomToString(reason);

        it(`:${reasonText}, returns the call of the formatter`, () => {
          const result = normalizeWaiting(
            reason,
            frame(myModule, myFun, [int1], formatterOpts),
          );

          const call = enterStep(result);
          assert.instanceOf(call, WaitingCall);

          const apply = sinon.stub().returns("my block");
          assert.equal(call.enter({apply}), "my block");

          sinon.assert.calledOnceWithExactly(
            apply,
            Type.alias("MyFormatter"),
            Type.atom("format_error"),
            sinon.match.object,
          );

          const [givenReason, stacktrace] = Type.listToArray(
            apply.firstCall.args[2],
          );

          assert.equal(givenReason, reason);
          assert.equal(Type.listLength(stacktrace), 1);

          assert.deepStrictEqual(
            result.finish(call.finish(fragmentsMap([[1, binary("one")]]))),
            detailed,
          );

          assert.deepStrictEqual(
            result.finish(call.recover(new HologramBoxedError(a))),
            plain,
          );
        });

        it(`:${reasonText}, calls nothing without a formatter`, () => {
          const result = normalizeWaiting(
            reason,
            frame(myModule, myFun, [int1]),
          );

          assert.deepStrictEqual(result.finish(enterStep(result)), plain);
        });
      }
    });
  });
});
